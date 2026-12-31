import SwiftUI

struct CacheManagementView: View {
	@State private var items: [PreviewCategory: PreviewUsage] = [:]
	@State private var total = PreviewUsage()
	@State private var unmanaged = PreviewUsage()
	@State private var clearing: PreviewCategory?
	@State private var message: String?
	@State private var working = false
	@State private var estimate: UInt64 = 0
	@State private var lastClear: PreviewClearResult?
	@State private var leased: Set<PreviewCategory> = []
	private let store = PublicPreviewCache.shared

	private func text(_ bytes: UInt64) -> String {
		ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
	}
	private func name(_ c: PreviewCategory) -> LocalizedStringKey {
		switch c {
        case .library: return "Library icon previews"
        case .bundled: return "Feather artwork previews"
        case .publicSources: return "Public source icons"
        }
	}

	var body: some View {
		List {
			Section {
				Button {
					Task {
						do {
							let url = try await store.folderURL()
							guard let files = url.toSharedDocumentsURL() else { throw PublicPreviewCache.Failure.unavailable }
							await UIApplication.shared.open(files)
						} catch { message = (error as? PublicPreviewCache.Failure)?.errorDescription ?? JobIssue.safe(error).reason.summary }
					}
				} label: { Label("Open Feather Cache in Files", systemImage: "folder") }
				LabeledContent("Managed logical size", value: text(total.logical))
				LabeledContent("Managed allocation", value: text(total.allocated))
				LabeledContent("Unique managed files", value: "\(total.files)")
			} footer: {
				Text("Only rebuildable previews are shared in Files. Eligible anonymous public source icons are stored as clean thumbnails. Other network images stay private. Credentials, packages and history are never cleared here.")
			}
			ForEach(PreviewCategory.allCases, id: \.self) { c in
				let u = items[c] ?? PreviewUsage()
				Section {
					LabeledContent("Logical size", value: text(u.logical))
					LabeledContent("Allocated size", value: text(u.allocated))
					if u.missing > 0 { LabeledContent("Missing or unavailable", value: "\(u.missing)") }
					if leased.contains(c) { Label("In use", systemImage: "lock.fill") }
					Button("Clear this category", role: .destructive) {
						perform {
							estimate = try await store.estimatedReclaim(c)
							clearing = c
						}
					}
						.disabled(working || leased.contains(c) || u.files + u.missing == 0)
				} header: { Text(name(c)) }
			}
			if unmanaged.files > 0 {
				Section {
					LabeledContent("Other regular files", value: "\(unmanaged.files)")
					LabeledContent("Logical size", value: text(unmanaged.logical))
					LabeledContent("Allocated size", value: text(unmanaged.allocated))
				} footer: { Text("Other files in Previews and Recovered Items are yours to review in Files. Cleanup never recursively erases unfamiliar folders.") }
			}
			Section {
				Button("Retry pending reclamation") { perform { try await store.reclaim() } }
					.disabled(working)
			} footer: {
				Text("Identical previews share one file across categories. Clearing a category keeps files still used elsewhere. Modified files are preserved; missing previews regenerate when needed. Allocated bytes are filesystem measurements, not a promise of free space.")
			}
			if let lastClear {
				Section("Last cleanup") {
					LabeledContent("Verified allocation unlinked", value: text(lastClear.measuredUnlinkedAllocation))
					if let delta = lastClear.volumeChange {
						LabeledContent("Observed volume free-space change", value: ByteCountFormatter.string(fromByteCount: delta, countStyle: .file))
					}
					Text("Free-space changes also reflect other activity on the device.").font(.footnote).foregroundStyle(.secondary)
				}
			}
			if let message { Text(message).font(.footnote) }
		}
		.navigationTitle("Preview cache")
		.task { await refresh() }
		.refreshable { await refresh() }
		.confirmationDialog("Clear selected previews?", isPresented: Binding(
			get: { clearing != nil }, set: { if !$0 { clearing = nil } }), presenting: clearing) { c in
			Button("Clear this category", role: .destructive) { perform { lastClear = try await store.clear(c) } }
			Button("Cancel", role: .cancel) {}
		} message: { _ in
			Text("Estimated removable allocation: \(text(estimate)). Shared and modified files are kept.")
		}
	}
	@MainActor private func refresh() async {
		do { let result = try await store.usage(); items = result.0; total = result.1; unmanaged = result.2
			var protected = Set<PreviewCategory>()
			for c in PreviewCategory.allCases {
				if await store.remainingLeaseCount(c) > 0 { protected.insert(c) }
			}
			leased = protected
		}
		catch { message = (error as? PublicPreviewCache.Failure)?.errorDescription ?? JobIssue.safe(error).reason.summary }
	}
	@MainActor private func perform(_ action: @escaping () async throws -> Void) {
		guard !working else { return }
		working = true; message = nil
		Task {
			do { try await action() } catch { message = (error as? PublicPreviewCache.Failure)?.errorDescription ?? JobIssue.safe(error).reason.summary }
			await refresh(); working = false
		}
	}
}
