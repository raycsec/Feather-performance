// Real system-managed downloads. Sources and signing material never enter the job journal or Live Activity.
import Foundation
import Combine
import UIKit

final class Download: Identifiable, @unchecked Sendable {
    @Published var progress = 0.0
    @Published var bytesDownloaded: Int64 = 0
    @Published var totalBytes: Int64 = 0
    @Published var unpackageProgress = 0.0
    var overallProgress: Double { onlyArchiving ? unpackageProgress : progress }
    var task: URLSessionDownloadTask?
    let id: String
    let jobID: UUID
    let url: URL
    let fileName: String
    let onlyArchiving: Bool
    var sourceProvenance: SourceAppProvenance?
    init(id: String, jobID: UUID = UUID(), url: URL, onlyArchiving: Bool = false, sourceProvenance: SourceAppProvenance? = nil) {
        self.id = id; self.jobID = jobID; self.url = url; self.fileName = url.lastPathComponent
        self.onlyArchiving = onlyArchiving; self.sourceProvenance = sourceProvenance
    }
}

@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()
    static let sessionIdentifier = (Bundle.main.bundleIdentifier ?? "Feather") + ".transfers.v1"
    @Published var downloads: [Download] = []
    var manualDownloads: [Download] { downloads.filter { isManualDownload($0.id) } }
    private var systemSession: URLSession!
    private var systemCompletion: (() -> Void)?
    private var deliveredEvents = false
    private var pendingProcessing = 0
    private struct Identity: Codable { let id: String; let jobID: UUID }

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true; config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 2
        systemSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        systemSession.getAllTasks { tasks in
            Task { @MainActor in
                for case let task as URLSessionDownloadTask in tasks { _ = self.reconnect(task) }
            }
        }
    }

    private func reconnect(_ task: URLSessionDownloadTask) -> Download? {
        if let current = downloads.first(where: { $0.task?.taskIdentifier == task.taskIdentifier }) { return current }
        guard let data = task.taskDescription?.data(using: .utf8),
              let identity = try? JSONDecoder().decode(Identity.self, from: data),
              let source = task.originalRequest?.url else { return nil }
        let download = Download(id: identity.id, jobID: identity.jobID, url: source)
        download.task = task
        guard JobCenter.shared.restoreTransfer(identity.jobID, title: "Download", onCancel: { [weak self] in self?.cancelTransfer(download) }) else {
            // Jobs deliberately cancelled/interrupted outside a relaunch must not be resurrected.
            return nil
        }
        downloads.append(download); return download
    }

    func startDownload(from url: URL, id: String = UUID().uuidString, sourceProvenance: SourceAppProvenance? = nil) -> Download {
        if let dl = downloads.first(where: { $0.url == url && $0.sourceProvenance == sourceProvenance }) { return dl }
        let dl = Download(id: id, url: url, sourceProvenance: sourceProvenance)
        let task = systemSession.downloadTask(with: url)
        let key = Identity(id: id, jobID: dl.jobID)
        if let encoded = try? JSONEncoder().encode(key) { task.taskDescription = String(data: encoded, encoding: .utf8) }
        dl.task = task
        JobCenter.shared.start(.download, title: "Download", stage: "Downloading", id: dl.jobID, systemTransfer: true,
                               onCancel: { [weak self] in self?.cancelTransfer(dl) })
        downloads.append(dl); task.resume(); return dl
    }
    func startArchive(from url: URL, id: String = UUID().uuidString) -> Download {
        let dl = Download(id: id, url: url, onlyArchiving: true); downloads.append(dl); return dl
    }
    func resumeDownload(_ download: Download) { download.task?.resume() }
    private func cancelTransfer(_ dl: Download) {
        dl.task?.cancel(); downloads.removeAll { $0.jobID == dl.jobID }
    }
    func cancelDownload(_ dl: Download) {
        JobCenter.shared.cancel(dl.jobID); cancelTransfer(dl)
    }
    func isManualDownload(_ string: String) -> Bool { string.contains("FeatherManualDownload") }
    func getDownload(by id: String) -> Download? { downloads.first { $0.id == id } }
    func getDownloadIndex(by id: String) -> Int? { downloads.firstIndex { $0.id == id } }
    func getDownloadTask(by task: URLSessionDownloadTask) -> Download? { downloads.first { $0.task == task } }

    // A caller-selected source (including a read-only provider URL) is NEVER ours to clean.
    func handlePachageFile(url: URL, dl: Download) throws { process(url, dl, owned: nil) }

    private func process(_ url: URL, _ dl: Download, owned work: URL?) {
        pendingProcessing += 1
        FR.handlePackageFile(url, download: dl) { error in
            Task { @MainActor in
                self.downloads.removeAll { $0.jobID == dl.jobID }
                if let work { try? FileManager.default.removeItem(at: work) }
                self.pendingProcessing -= 1
                self.completeSystemEventsIfReady()
                if error != nil { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            }
        }
    }

    private func didReceive(_ task: URLSessionDownloadTask, at temporary: URL) {
        guard let dl = reconnect(task) else { return }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FeatherDownload_" + UUID().uuidString, isDirectory: true)
        let file = root.appendingPathComponent("Download.ipa")
        do {
            guard let status = (task.response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { throw URLError(.badServerResponse) }
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
            // The system URL is invalid after the delegate returns. Take ownership without copying.
            try fm.moveItem(at: temporary, to: file)
            process(file, dl, owned: root)
        } catch {
            try? fm.removeItem(at: root)
            JobCenter.shared.fail(dl.jobID, message: "Download could not be staged.")
            downloads.removeAll { $0.jobID == dl.jobID }
        }
    }

    func resumeEvents(_ completion: @escaping () -> Void) {
        systemCompletion = completion
        completeSystemEventsIfReady()
    }
    private func completeSystemEventsIfReady() {
        guard pendingProcessing == 0, deliveredEvents, let completion = systemCompletion else { return }
        systemCompletion = nil; deliveredEvents = false; completion()
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // This session is created with OperationQueue.main, including relaunch delivery.
        MainActor.assumeIsolated { didReceive(downloadTask, at: location) }
    }
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite total: Int64) {
        MainActor.assumeIsolated {
            guard let dl = reconnect(downloadTask) else { return }
            dl.bytesDownloaded = totalBytesWritten; dl.totalBytes = total
            if total > 0 { dl.progress = min(1, Double(totalBytesWritten) / Double(total)) }
            JobCenter.shared.progress(dl.jobID, stage: "Downloading", current: totalBytesWritten, total: total > 0 ? total : nil, unit: .bytes)
        }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            guard let dlTask = task as? URLSessionDownloadTask, let dl = reconnect(dlTask) else { return }
            if (error as NSError).code == NSURLErrorCancelled { JobCenter.shared.cancel(dl.jobID) }
            else { JobCenter.shared.fail(dl.jobID, message: "Download failed. Retry when connected.") }
            downloads.removeAll { $0.jobID == dl.jobID }
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { deliveredEvents = true; completeSystemEventsIfReady() }
    }
}

extension AppDelegate {
    @MainActor
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.sessionIdentifier else { completionHandler(); return }
        DownloadManager.shared.resumeEvents(completionHandler)
    }
}
