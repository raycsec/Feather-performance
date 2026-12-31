import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct DiagnosticsView: View {
	@State private var summary: DiagnosticSummary?
	@State private var rows: [DiagnosticRow] = []
	@State private var query = ""
	@State private var filter = DiagnosticFilter()
	@State private var requestID = UUID()
	@State private var pageTask: Task<Void,Never>?
	@State private var more = false
	@State private var busy = false
	@State private var problem: String?
	@State private var confirming = false
	@State private var newLimit: Int64?
	@State private var pickFolder = false
	@State private var includeLocal = false
	@State private var share: DiagnosticShare?
	private let store = JobDiagnostics.shared

	var body: some View {
		List {
			Section {
				let runtime = UIDevice.current.systemName + " " + UIDevice.current.systemVersion
				LabeledContent(issueText("Operating system"), value: runtime)
					.accessibilityLabel(issueText("Operating system")).accessibilityValue(Text(verbatim: runtime))
					.accessibilityIdentifier("diagnostics.osVersion")
				if let summary {
					LabeledContent(TaskWords.text("Disk usage")) {
						Text(verbatim: summary.available
							? "\(size(summary.usedBytes)) / \(size(summary.limitBytes))" : TaskWords.text("Unavailable"))
					}
					Menu {
						ForEach(DiagnosticRing.choices, id: \.self) { limit in
							Button {
								if limit < summary.limitBytes { newLimit = limit; confirming = true }
								else { resize(limit) }
							} label: {
								if limit == summary.limitBytes { Label(size(limit), systemImage: "checkmark") }
								else { Text(verbatim: size(limit)) }
							}
						}
					} label: { Label(TaskWords.text("Retention limit"), systemImage: "externaldrive") }
					if !summary.available || summary.dropped > 0 {
						Text(verbatim: TaskWords.text("Some diagnostics could not be saved.")).foregroundStyle(.secondary)
					}
				}
			} footer: {
				Text(verbatim: issueText("Names, bundle identifiers and system codes stay on this device unless you include them in an export."))
			}

			Section {
				Toggle(TaskWords.text("Errors and interruptions only"), isOn: Binding(get: { filter.errorsOnly }, set: {
					filter.errorsOnly = $0; reload()
				})).accessibilityIdentifier("diagnostics.errors")
				TextField(TaskWords.text("Task UUID (optional)"), text: $query)
					.textInputAutocapitalization(.never).autocorrectionDisabled()
					.onSubmit { applyQuery() }
				Button(TaskWords.text("Apply task filter")) { applyQuery() }
				if filter.job != nil {
					Button(TaskWords.text("All tasks")) { query = ""; filter.job = nil; reload() }
				}
				Toggle(issueText("Include local details in export"), isOn: $includeLocal)
				Button { pickFolder = true } label: { Label(TaskWords.text("Export filtered logs"), systemImage: "square.and.arrow.up") }
				Button(role: .destructive) {
					newLimit = nil; confirming = true
				} label: { Label(TaskWords.text("Clear matching events"), systemImage: "trash") }
			}

			Section(TaskWords.text("Events (newest first)")) {
				if rows.isEmpty && !busy {
					Text(verbatim: TaskWords.text("No matching events")).foregroundStyle(.secondary)
				}
				ForEach(rows) { row in
					eventRow(row.event)
				}
				if more {
					Button(TaskWords.text("Show older events")) { load(older: true) }
				}
				if busy { ProgressView() }
			}
		}
		.navigationTitle(TaskWords.text("Task diagnostics"))
		.onAppear { reload() }
		.onDisappear { pageTask?.cancel(); pageTask = nil; requestID = UUID() }
		.toolbar { Button { reload() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel(TaskWords.text("Refresh")).accessibilityIdentifier("diagnostics.refresh") }
		.confirmationDialog(TaskWords.text(newLimit == nil ? "Delete matching log events?" : "Reduce retention and evict old segments?"),
							isPresented: $confirming, titleVisibility: .visible) {
			Button(TaskWords.text("Confirm"), role: .destructive) {
				if let newLimit { resize(newLimit) }
				else {
					let selection = filter
					Task {
						do { try await store.clear(selection); reload() }
						catch { failed() }
					}
				}
			}
			Button(TaskWords.text("Cancel"), role: .cancel) { }
		}
		.alert(TaskWords.text("Diagnostics"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
			Button(TaskWords.text("Done")) { problem = nil }
		} message: { Text(verbatim: problem ?? "") }
		.fileImporter(isPresented: $pickFolder, allowedContentTypes: [.folder]) { result in
			guard case let .success(folder) = result else { return }
			let selection = filter
			Task { await export(selection, folder: folder) }
		}
		.sheet(item: $share) { export in DiagnosticShareSheet(url: export.file) }
	}

	private func eventRow(_ event: DiagnosticEvent) -> some View {
		VStack(alignment: .leading, spacing: 4) {
			Label {
				Text(verbatim: [event.kind.map { $0.publicOperation(event.presentationPurpose).title }, event.action.title, event.phase.map { TaskWords.text($0.rawValue) }]
					.compactMap { $0 }.joined(separator: " · "))
			} icon: { Image(systemName: event.isError ? "exclamationmark.triangle" : "list.bullet") }
			Text(event.at, format: .dateTime.year().month().day().hour().minute().second())
				.font(.caption).foregroundStyle(.secondary)
			if let job = event.job {
				Button { query = job.uuidString; filter.job = job; reload() } label: {
					Text(verbatim: job.uuidString).font(.caption.monospaced())
				}
				.buttonStyle(.borderless)
				.accessibilityHint(TaskWords.text("Shows only this task"))
			}
			if let measurement = event.displayMeasurement {
				Text(verbatim: measurement).font(.caption)
			}
			if let reason = event.reason {
				if event.isError {
					JobIssueView(issue: JobIssue(id: event.job, phase: event.phase, reason: reason))
				} else {
					Text(verbatim: reason.summary).font(.caption)
				}
			}
			if let local = event.local, !local.isEmpty {
				DisclosureGroup(issueText("Local details")) {
					if let location=local.archiveRead {
                    LabeledContent(issueText("ZIP record"),value:location.part.title)
                    if let n=location.offset { LabeledContent(issueText("Archive byte offset"),value:n.formatted()) }
                }
                if let path = local.relativePath { LabeledContent(issueText("Relative path"), value: path) }
					else if let archive = local.archive { LabeledContent(issueText("Package"), value: archive) }
					if let bid = local.bundleID { LabeledContent(issueText("Bundle identifier"), value: bid) }
					if let domain = local.domain, let code = local.code {
						LabeledContent(domain == .reviewedSigner ? issueText("Reason code") : issueText("System error"), value: "\(domain.rawValue) \(code)")
					}
				}
				.font(.caption)
			}
			if let elapsed = event.elapsedSeconds {
				Text(verbatim: TaskWords.format("Elapsed %@", TaskWords.duration(elapsed))).font(.caption)
			}
			if let n=event.receivedPackageBytes { LabeledContent(issueText("Received package bytes"),value:n.formatted()).font(.caption) }
            if let facts=event.archiveReuse { ArchiveReuseDetails(facts:facts) }
			if let rate = event.displayRate {
				Text(verbatim: rate).font(.caption)
			}
		}
		.padding(.vertical, 3)
	}

	private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
	private func failed() { problem = TaskWords.text("Could not access or update logs.") }

	private func applyQuery() {
		let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
		if value.isEmpty { filter.job = nil }
		else if let id = UUID(uuidString: value) { filter.job = id }
		else { problem = TaskWords.text("Enter a complete task UUID."); return }
		reload()
	}

	private func resize(_ limit: Int64) {
		Task {
			do { try await store.resize(limit); reload() }
			catch { failed() }
		}
	}

	private func reload() { rows = []; more = false; load(older: false) }

	private func load(older: Bool) {
		let token = UUID(), selection = filter
		let before = older ? rows.last?.cursor : nil
		pageTask?.cancel()
		requestID = token; busy = true
        let existingSummary = older ? summary : nil
        pageTask = Task {
            // Paginating the same query does not require a full rescan of every
            // segment allocation. Refresh and new filters still remeasure.
            let current: DiagnosticSummary
            if let existingSummary { current = existingSummary }
            else { current = await store.summary() }
            guard !Task.isCancelled else { return }
			do {
				let page = try await store.page(selection, before: before)
				guard token == requestID else { return }
				summary = current
				rows = page // bounded-memory pagination; Refresh returns to the newest page
				more = page.count == 100; busy = false
			} catch {
				guard token == requestID else { return }
				summary = current; busy = false; failed()
			}
		}
	}

	private func export(_ filter: DiagnosticFilter, folder: URL) async {
		let scoped = folder.startAccessingSecurityScopedResource()
		let full = includeLocal; includeLocal = false
		do {
			let file = try await store.export(filter, to: folder, includeLocal: full)
			share = DiagnosticShare(file: file, scopedFolder: scoped ? folder : nil)
		} catch {
			if scoped { folder.stopAccessingSecurityScopedResource() }
			let cause = JobIssue.safe(error).reason
			problem = [cause.summary, cause.nextStep].compactMap { $0 }.joined(separator: " ")
		}
	}
}

/// User-selected output belongs to the user, not the retention ring. Release the
/// provider grant after the system share sheet is dismissed, not before sharing.
private final class DiagnosticShare: Identifiable {
	let id = UUID()
	let file: URL, scopedFolder: URL?
	init(file: URL, scopedFolder: URL?) { self.file = file; self.scopedFolder = scopedFolder }
	deinit { scopedFolder?.stopAccessingSecurityScopedResource() }
}
private struct DiagnosticShareSheet: UIViewControllerRepresentable {
	let url: URL
	func makeUIViewController(context: Context) -> UIActivityViewController {
		UIActivityViewController(activityItems: [url], applicationActivities: nil)
	}
	func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
