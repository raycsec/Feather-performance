// The system picker's grant belongs to its completion, not to a later view or
// job. Keep that original URL alive while the two coordinated readers inspect
// and import it. The lease does not copy, bookmark or write the selected file.
import Foundation
#if canImport(Combine)
import Combine
#endif

private final class PickedReadLease {
    let url: URL
    private let scoped: Bool
    init(_ url: URL) {
        self.url = url
        scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

@MainActor final class LibraryFileImport: ObservableObject {
    static let shared = LibraryFileImport()

    struct Failure: Identifiable {
        let id = UUID()
        let file: String?
        let reason: String
        init(_ reason: String, source: URL? = nil) {
            self.reason = reason
            // In-memory, path-free UI only. Never send a private name to diagnostics or ActivityKit.
            file = source.map { String($0.lastPathComponent.components(separatedBy: .controlCharacters).joined().prefix(128)) }
        }
    }

    struct Batch {
        var total = 0, completed = 0, imported = 0
        var reading = false
        var stopped = false
        var issues: [Failure] = []
        var busy: Bool { completed < total && !stopped }
    }
    @Published private(set) var batch: Batch?
    var busy: Bool { batch?.busy == true }

    private var worker: Task<Void, Never>?
    func cancelReading() {
        if busy && batch?.reading == true { worker?.cancel() }
    }
    func clear() { if !busy { batch = nil } }

    // Called synchronously from the real picker completion. SwiftUI owns the
    // system presentation. Its dismissal is never interpreted as a selection.
    func receive(_ result: Result<[URL], Error>) {
        guard !busy else { return } // one picker / one foreground selection at once
        switch result {
        case let .failure(error):
            let reason = DiagnosticReason.failure(error)
            if reason != .userCancelled { batch = Batch(issues: [Failure(reason.summaryAndNextStep)]) }
        case let .success(urls):
            guard !urls.isEmpty else { return }
            guard urls.count <= 32 else { batch = Batch(issues: [Failure(ExternalDocumentKind.limited.guidance)]); return }
            var leases = urls.map { Optional(PickedReadLease($0)) }
            batch = Batch(total: leases.count, reading: true)
            worker = Task { @MainActor in
                defer { worker = nil }
                // Only one source is classified at a time, even for 32 entries.
                // A blocked Files provider leaves an actual, visible Reading state.
                for i in leases.indices {
                    guard let lease = leases[i] else { continue }
                    batch?.reading = true
                    let kind = await ExternalDocument.recognize(lease.url)
                    if Task.isCancelled {
                        batch?.issues.append(Failure(DiagnosticReason.userCancelled.summary))
                        batch?.stopped = true
                        return
                    }
                    if kind != .appArchive {
                        batch?.issues.append(Failure(kind.guidance, source: lease.url))
                    } else if !LibraryAccess.shared.ready {
                        batch?.issues.append(Failure(DiagnosticReason.libraryUnavailable.summaryAndNextStep, source: lease.url))
                    } else {
                        batch?.reading = false
                        let error: Error? = await withCheckedContinuation { continuation in
                            let manager = DownloadManager.shared
                            let download = manager.startArchive(from: lease.url, id: "FeatherManualDownload_\(UUID().uuidString)")
                            manager.importArchive(download) { error in continuation.resume(returning: error) }
                        }
                        if let error { batch?.issues.append(Failure(DiagnosticReason.failure(error).summaryAndNextStep, source: lease.url)) }
                        else { batch?.imported += 1 }
                    }
                    withExtendedLifetime(lease) {} // includes final import callback, not only recognition
                    leases[i] = nil
                    batch?.completed += 1
                }
            }
        }
    }

}
