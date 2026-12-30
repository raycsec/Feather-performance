// Real system-managed downloads. Sources and signing material never enter the job journal or Live Activity.
import Foundation
import Combine
import UIKit
import CryptoKit

final class Download: Identifiable, @unchecked Sendable {
    @Published var progress = 0.0
    @Published var bytesDownloaded: Int64 = 0
    @Published var totalBytes: Int64 = 0
    @Published var unpackageProgress = 0.0
    var overallProgress: Double { onlyArchiving ? unpackageProgress : progress }
    var task: URLSessionDownloadTask?
    var inboxVersionID: UUID?
    var rowKey = ""
    var manual = false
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
    var manualDownloads: [Download] { downloads.filter { $0.manual || isManualDownload($0.id) } }
    private var systemSession: URLSession!
    private var completionGate = DownloadEventGate()
    private var processing = Set<UUID>()
    private var scanInProgress = false
    private var fresh: [Int:InboxReceipt] = [:]
    private var cancellationObserver: AnyCancellable?
    private var revokedIDs = Set<UUID>()
    private var foregroundObservers: [NSObjectProtocol] = []
    private struct LegacyIdentity: Decodable { let id: String; let jobID: UUID }
    nonisolated private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    nonisolated private static func decode(_ task: URLSessionTask) -> InboxIdentity? {
        guard let value = task.taskDescription, value.utf8.count <= 16384, let data=value.data(using:.utf8) else { return nil }
        if let v=try? JSONDecoder().decode(InboxIdentity.self,from:data),v.valid { return v }
        // Compatibility with already running v1 tasks. Their old id may embed a URL. Never persist it again.
        guard let legacy=try? JSONDecoder().decode(LegacyIdentity.self,from:data) else { return nil }
        return InboxIdentity(jobID:legacy.jobID,rowKey:digest(legacy.id),manual:legacy.id.hasPrefix("FeatherManualDownload_"),source:nil)
    }
    private static func sourceHint(_ p:SourceAppProvenance?) -> InboxSource? {
        guard let p, let repo=Storage.shared.getSources().first(where:{$0.sourceURL==p.sourceRepositoryURL}),
              !repo.objectID.isTemporaryID else { return nil }
        let hint=InboxSource(repositoryKey:digest(repo.objectID.uriRepresentation().absoluteString),bundleID:p.sourceAppIdentifier,version:p.sourceAppVersion)
        return hint.valid ? hint : nil
    }
    private static func provenance(_ hint: InboxSource?) -> SourceAppProvenance? {
        guard let hint, hint.valid, let repo=Storage.shared.getSources().first(where:{
            digest($0.objectID.uriRepresentation().absoluteString)==hint.repositoryKey
        }), let url=repo.sourceURL else { return nil }
        return SourceAppProvenance(sourceRepositoryURL:url,sourceRepositoryIdentifier:repo.identifier,sourceRepositoryName:repo.name,
            sourceAppIdentifier:hint.bundleID,sourceAppName:nil,sourceAppVersion:hint.version,sourceAppVersionDate:nil,sourceAppDownloadURL:nil)
    }

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true; config.isDiscretionary = false
        config.httpMaximumConnectionsPerHost = 2
        // Durable rename/fsync happens here before the temporary URL expires; never on the UI thread.
        let q=OperationQueue()
        q.name="Feather.background-transfer.events"; q.maxConcurrentOperationCount=1; q.qualityOfService = .utility
        systemSession = URLSession(configuration:config,delegate:self,delegateQueue:q)
        systemSession.getAllTasks { tasks in
            DispatchQueue.main.async {
                for case let task as URLSessionDownloadTask in tasks { _ = self.reconnect(task) }
            }
        }
        cancellationObserver = JobCenter.shared.$jobs.sink { [weak self] rows in
            guard let self else { return }
            for row in rows where self.processing.contains(row.id) && row.status == .cancelled {
                if self.revokedIDs.insert(row.id).inserted {
                    Task.detached(priority:.utility) { try? DownloadInbox.shared.revoke(row.id) }
                }
            }
        }
        for name in [UIApplication.didBecomeActiveNotification,UIApplication.protectedDataDidBecomeAvailableNotification] {
            foregroundObservers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recoverForeground() }
            })
        }
        DispatchQueue.main.async { self.recoverForeground() }
    }
    private func reconnect(_ task: URLSessionDownloadTask) -> Download? {
        if let dl=downloads.first(where:{$0.task?.taskIdentifier==task.taskIdentifier}) { return dl }
        guard let key=Self.decode(task), let source=task.originalRequest?.url,
              !processing.contains(key.jobID) else { return nil }
        let download=Download(id:key.rowKey,jobID:key.jobID,url:source,sourceProvenance:Self.provenance(key.source))
        download.rowKey=key.rowKey; download.manual=key.manual; download.task=task
        guard JobCenter.shared.restoreTransfer(key.jobID,title:"Download",onCancel:{ [weak self] in self?.cancelTransfer(download) }) else { return nil }
        if let clean=try? JSONEncoder().encode(key) { task.taskDescription=String(data:clean,encoding:.utf8) }
        downloads.append(download); return download
    }
    func startDownload(from url: URL, id: String = UUID().uuidString, sourceProvenance: SourceAppProvenance? = nil) -> Download {
        let rowKey=Self.digest(id)
        if let d=downloads.first(where:{$0.rowKey==rowKey || ($0.url==url && $0.sourceProvenance==sourceProvenance)}) { return d }
        let dl=Download(id:id,url:url,sourceProvenance:sourceProvenance)
        let task=systemSession.downloadTask(with:url)
        let key=InboxIdentity(jobID:dl.jobID,rowKey:rowKey,manual:id.hasPrefix("FeatherManualDownload_"),source:Self.sourceHint(sourceProvenance))
        dl.task=task; dl.rowKey=key.rowKey; dl.manual=key.manual
        if let encoded=try? JSONEncoder().encode(key) { task.taskDescription=String(data:encoded,encoding:.utf8) }
        JobCenter.shared.start(.download,title:"Download",stage:"Downloading",id:dl.jobID,systemTransfer:true,onCancel:{ [weak self] in self?.cancelTransfer(dl) })
        downloads.append(dl); task.resume(); return dl
    }
    func startArchive(from url: URL, id: String = UUID().uuidString) -> Download {
        let dl = Download(id: id, url: url, onlyArchiving: true); downloads.append(dl); return dl
    }
    func resumeDownload(_ download: Download) { download.task?.resume() }
    private func cancelTransfer(_ dl: Download) {
        dl.task?.cancel()
        Task.detached(priority:.utility) { try? DownloadInbox.shared.revoke(dl.jobID) }
        downloads.removeAll { $0.jobID == dl.jobID }
    }
    func cancelDownload(_ dl: Download) {
        JobCenter.shared.cancel(dl.jobID); cancelTransfer(dl)
    }
    func isManualDownload(_ string: String) -> Bool { string.contains("FeatherManualDownload") }
    func getDownload(by id: String) -> Download? {
        if let d=downloads.first(where:{$0.id==id}) { return d }
        guard !downloads.isEmpty else { return nil }
        let k=Self.digest(id); return downloads.first { $0.rowKey==k }
    }
    func getDownloadIndex(by id: String) -> Int? { downloads.firstIndex { $0.id == id } }
    func getDownloadTask(by task: URLSessionDownloadTask) -> Download? { downloads.first { $0.task == task } }

    // External provider and picker URLs never enter the inbox and are never removed by this manager.
    func handlePachageFile(url: URL, dl: Download) throws {
        FR.handlePackageFile(url,download:dl) { error in
            DispatchQueue.main.async {
                self.downloads.removeAll { $0.jobID==dl.jobID }
                if error != nil { UINotificationFeedbackGenerator().notificationOccurred(.error) }
            }
        }
    }
    private func discard(_ id:UUID) { Task.detached(priority:.utility) { try? DownloadInbox.shared.discard(id) } }

    private func recoverForeground() {
        guard UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable, !scanInProgress else { return }
        guard JobCenter.shared.reconcileJournalAfterUnlock() else { return }
        scanInProgress=true
        Task {
            defer { scanInProgress=false }
            do {
                let list=try await Task.detached(priority:.utility) { try DownloadInbox.shared.scan() }.value
                guard UIApplication.shared.applicationState == .active else { return }
                for id in list.expired { markUnavailable(id, message:"The temporary downloaded archive expired. Download it again.") }
                for receipt in list.ready where !fresh.values.contains(where:{$0.identity.jobID==receipt.identity.jobID}) {
                    begin(receipt,fromCallback:false)
                }
            } catch {
                // Never infer absence from a locked/inaccessible inbox. Reconcile on next foreground/unlock.
            }
        }
    }
    private func markUnavailable(_ id:UUID,message:String) {
        let jobs=JobCenter.shared
        if jobs.restoreInbox(id,foreground:true,onCancel:{}) { jobs.fail(id,message:message) }
    }
    private func begin(_ receipt:InboxReceipt,fromCallback:Bool) {
        let key=receipt.identity, id=key.jobID, jobs=JobCenter.shared
        guard !processing.contains(id) else { return }
        jobs.bootstrap()
        if let old=jobs.jobs.first(where:{$0.id==id}), [.failed,.cancelled,.succeeded,.handedOff].contains(old.status) {
            discard(id); return
        }
        // Never turn a receipt into fresh authorization. Recovery of interrupted CPU work runs only
        // in an active, unlocked foreground; a newly delivered live download may continue in background.
        let foreground=UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
        guard foreground || fromCallback else { return }
        let validationSignal=TransferCancellation()
        guard jobs.restoreInbox(id,foreground:foreground,onCancel:{
            validationSignal.cancel()
            if jobs.jobs.first(where:{$0.id==id})?.status == .cancelled {
                Task.detached(priority:.utility) { try? DownloadInbox.shared.revoke(id) }
            }
        }) else { return }
        processing.insert(id)
        let dl:Download
        if let current=downloads.first(where:{$0.jobID==id}) { dl=current }
        else {
            // No original URL is required after delivery. Use an inert, non-network display placeholder.
            dl=Download(id:key.rowKey,jobID:id,url:URL(fileURLWithPath:"/Download.ipa"),sourceProvenance:Self.provenance(key.source))
            dl.rowKey=key.rowKey; dl.manual=key.manual; downloads.append(dl)
        }
        dl.task=nil
        dl.sourceProvenance=Self.provenance(key.source) // no persisted download link, even on the original live delivery
        jobs.requestProcessingTime(id)
        Task {
            do {
                // Critical crash window: Core Data committed but the app hadn't acknowledged the inbox.
                if let publication=receipt.publication, try LibraryPayload.exists("Imported",publication,storage:.shared) {
                    // Cross-process post-commit verification can stream a large version too.
                    // It participates in the same bounded IO scheduler as ordinary imports.
                    try await jobs.acquire(id,resource:.io)
                    defer { jobs.release(id) }
                    try jobs.checkRunning(id)
                    jobs.progress(id,stage:"Reading")
                    guard BundleSnapshots.shared.hasVersion(publication), LibraryPayload.hasProjection(publication) else {
                        jobs.fail(id,message:"An import entry already exists but its files are unavailable. Check the Library.")
                        discard(id); forget(id); return
                    }
                    _ = try await BundleSnapshots.shared.validate(version:publication,cancelled:{ validationSignal.isCancelled })
                    try jobs.checkRunning(id)
                    jobs.finish(id); discard(id); forget(id); return
                }
                let claim=try await Task.detached(priority:.utility) { try DownloadInbox.shared.claim(id, previous:receipt.publication) }.value
                guard jobs.jobs.first(where:{$0.id==id})?.status == .running else {
                    let keep=jobs.jobs.first(where:{$0.id==id})?.status == .interrupted
                    await Task.detached(priority:.utility) { try? DownloadInbox.shared.release(claim,retain:keep) }.value
                    forget(id); return
                }
                dl.inboxVersionID=claim.receipt.publication
                // Acquire OS CPU time independently of the URLSession delivery contract.
                FR.handlePackageFile(claim.file,download:dl) { error in
                    Task { @MainActor in
                        let state=jobs.jobs.first(where:{$0.id==id})?.status
                        // Native cancellation/expiration can take time to unwind. Retain the file
                        // until the consumer returns; only an interrupted attempt is eligible for recovery.
                        await Task.detached(priority:.utility) { try? DownloadInbox.shared.release(claim,retain:state == .interrupted) }.value
                        self.forget(id)
                        if error != nil && state == .failed { UINotificationFeedbackGenerator().notificationOccurred(.error) }
                    }
                }
            } catch {
                // Inability to inspect the library or claim a protected receipt is not proof the
                // input vanished. Keep it for a later unlocked foreground instead of redownloading.
                jobs.setCancellation(id,handler:nil)
                jobs.interrupt(id,message:"Downloaded archive could not be opened. Unlock the device and return to Feather.")
                forget(id)
            }
        }
    }
    private func forget(_ id:UUID) { processing.remove(id); revokedIDs.remove(id); downloads.removeAll { $0.jobID==id } }
    func resumeEvents(_ completion:@escaping ()->Void) { completionGate.accept(completion) }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session:URLSession,downloadTask task:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        guard let key=Self.decode(task) else { return }
        do {
            guard let http=task.response as? HTTPURLResponse else { throw InboxError.partialTransfer }
            let response=TransferResponse(status:http.statusCode,expected:http.expectedContentLength >= 0 ? http.expectedContentLength : nil,
                range:http.value(forHTTPHeaderField:"Content-Range"),encoding:http.value(forHTTPHeaderField:"Content-Encoding"))
            let receipt=try DownloadInbox.shared.receive(systemFile:location,identity:key,response:response) { expired in
                DispatchQueue.main.async {
                    for id in expired { self.markUnavailable(id,message:"The temporary downloaded archive expired. Download it again.") }
                }
            }
            DispatchQueue.main.async { self.completionGate.event(); self.fresh[task.taskIdentifier]=receipt }
        } catch {
            // A UUID collision/late duplicate is not authority to fail or remove an existing import.
            if (error as? InboxError) == .conflict { return }
            let message = (error as? InboxError) == .capacity ? "Temporary archive inbox is full. Finish pending imports and try again." :
                "Download was incomplete or could not be saved. Check storage and retry."
            DispatchQueue.main.async {
                self.completionGate.event()
                guard !self.processing.contains(key.jobID) else { return }
                if self.reconnect(task) != nil { JobCenter.shared.fail(key.jobID,message:message); self.forget(key.jobID); self.discard(key.jobID) }
            }
        }
    }
    nonisolated func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didWriteData bytesWritten:Int64,
                                totalBytesWritten:Int64,totalBytesExpectedToWrite total:Int64) {
        DispatchQueue.main.async {
            self.completionGate.event()
            guard let d=self.reconnect(downloadTask), !self.processing.contains(d.jobID) else { return }
            d.bytesDownloaded=totalBytesWritten; d.totalBytes=total
            if total>0 { d.progress=min(1,Double(totalBytesWritten)/Double(total)) }
            JobCenter.shared.progress(d.jobID,stage:"Downloading",current:totalBytesWritten,total:total>0 ? total:nil,unit:.bytes)
        }
    }
    nonisolated func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard let task=task as? URLSessionDownloadTask, let key=Self.decode(task) else { return }
        DispatchQueue.main.async {
            self.completionGate.event()
            let receipt=self.fresh.removeValue(forKey:task.taskIdentifier)
            guard let error else {
                if let receipt { self.begin(receipt,fromCallback:true) }
                return
            }
            guard !self.processing.contains(key.jobID) else { return }
            guard let dl=self.reconnect(task) else {
                if receipt != nil { self.discard(key.jobID) }
                return
            }
            if (error as NSError).code==NSURLErrorCancelled { JobCenter.shared.cancel(dl.jobID) }
            else { JobCenter.shared.fail(dl.jobID,message:"Download failed. Retry when connected.") }
            self.forget(dl.jobID); self.discard(dl.jobID)
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session:URLSession) {
        // Serial delegate ordering means all temporary files were durably accepted (or reported failed).
        // There is deliberately no dependency on hashing, extracting, indexing, or importing an IPA.
        DispatchQueue.main.async { self.completionGate.drained() }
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
