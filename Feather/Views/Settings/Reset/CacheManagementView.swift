import SwiftUI

struct CacheManagementView: View {
	@State private var items: [PreviewCategory: PreviewUsage] = [:]
	@State private var total = PreviewUsage()
	@State private var clearing: PreviewCategory?
	@State private var message: String?
	@State private var working = false
	private let store = PublicPreviewCache.shared

	private func text(_ bytes: UInt64) -> String {
		ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
	}
	private func name(_ c: PreviewCategory) -> LocalizedStringKey {
		c == .library ? "Library icon previews" : "Feather artwork previews"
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
						} catch { message = error.localizedDescription }
					}
				} label: { Label("Open Feather Cache in Files", systemImage: "folder") }
				LabeledContent("Unique logical bytes", value: text(total.logical))
				LabeledContent("Allocated on disk", value: text(total.allocated))
				LabeledContent("Unique files", value: "\(total.files)")
			} footer: {
				Text("Only rebuildable previews are shared in Files. Network images may be private and stay in the separate network cache. Credentials, installed packages and operation history are never cleared here.")
			}
			ForEach(PreviewCategory.allCases, id: \.self) { c in
				let u = items[c] ?? PreviewUsage()
				Section {
					LabeledContent("Logical size", value: text(u.logical))
					LabeledContent("Allocated size", value: text(u.allocated))
					if u.missing > 0 { LabeledContent("Missing or unavailable", value: "\(u.missing)") }
					Button("Clear this category", role: .destructive) { clearing = c }
						.disabled(working || u.files + u.missing == 0)
				} header: { Text(name(c)) }
			}
			Section {
				Button("Retry pending reclamation") { perform { try await store.reclaim() } }
					.disabled(working)
			} footer: {
				Text("Identical previews share one file across categories. Clearing a category keeps files still used elsewhere. Modified files are preserved; missing previews regenerate when needed. Allocated bytes are filesystem measurements, not a promise of free space.")
			}
			if let message { Text(message).font(.footnote) }
		}
		.navigationTitle("Preview cache")
		.task { await refresh() }
		.refreshable { await refresh() }
		.confirmationDialog("Clear selected previews?", isPresented: Binding(
			get: { clearing != nil }, set: { if !$0 { clearing = nil } }), presenting: clearing) { c in
			Button("Clear this category", role: .destructive) { perform { try await store.clear(c) } }
			Button("Cancel", role: .cancel) {}
		}
	}
	@MainActor private func refresh() async {
		do { let result = try await store.usage(); items = result.0; total = result.1 }
		catch { message = error.localizedDescription }
	}
	@MainActor private func perform(_ action: @escaping () async throws -> Void) {
		guard !working else { return }
		working = true; message = nil
		Task {
			do { try await action() } catch { message = error.localizedDescription }
			await refresh(); working = false
		}
	}
}
