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
    // Nil until the first real background URLSession inventory completes.
    // Presentation evidence only, never persisted, never starts a transfer.
    @Published private(set) var activityTransferInventory: [UUID:Int]?
    var manualDownloads: [Download] { downloads.filter { $0.manual || isManualDownload($0.id) } }
    private var systemSession: URLSession!
    private var completionGate = DownloadEventGate()
    private struct ProgressSample: Sendable {
        let task: URLSessionDownloadTask
        let done: Int64, total: Int64
    }
    nonisolated private let progressMailbox = DownloadProgressMailbox<ProgressSample>()
    private var processing = Set<UUID>()
    private var retryProbes:[UUID:Task<Void,Never>]=[:]
    private var scanInProgress = false
    private var fresh: [Int:InboxReceipt] = [:]
    private var cancellationObserver: AnyCancellable?
    private var revokedIDs = Set<UUID>()
    private var foregroundObservers: [NSObjectProtocol] = []
    private struct LegacyIdentity: Decodable { let id: String; let jobID: UUID }
    nonisolated private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
    }
    nonisolated private static func token(_ task:URLSessionTask)->DownloadRetryToken? {
        guard let value = task.taskDescription, value.utf8.count <= 16384, let data=value.data(using:.utf8) else { return nil }
        if let t=try? JSONDecoder().decode(DownloadRetryToken.self,from:data),t.valid {return t}
        if let v=try? JSONDecoder().decode(InboxIdentity.self,from:data),v.valid {return DownloadRetryToken(identity:v,generation:0,validator:nil)}
        // Compatibility with already running v1 tasks. Their old id may embed a URL. Never persist it again.
        guard let legacy=try? JSONDecoder().decode(LegacyIdentity.self,from:data) else { return nil }
        return DownloadRetryToken(identity:InboxIdentity(jobID:legacy.jobID,rowKey:digest(legacy.id),manual:legacy.id.hasPrefix("FeatherManualDownload_"),source:nil),generation:0,validator:nil)
    }
    nonisolated private static func decode(_ task:URLSessionTask)->InboxIdentity? {token(task)?.identity}
    nonisolated private static func fingerprint(_ r:HTTPURLResponse)->DownloadValidator? {
        guard let url=r.url,let tag=DownloadRetry.strongTag(r.value(forHTTPHeaderField:"ETag")),let n=DownloadRetry.total(r) else{return nil}
        return DownloadValidator(digest:digest(url.absoluteString+"\u{0}"+tag),length:n)
    }
    private static func sourceHint(_ p:SourceAppProvenance?) -> InboxSource? {
        guard LibraryAccess.shared.ready, let p, let repo=Storage.shared.getSources().first(where:{$0.sourceURL==p.sourceRepositoryURL}),
              !repo.objectID.isTemporaryID else { return nil }
        let hint=InboxSource(repositoryKey:digest(repo.objectID.uriRepresentation().absoluteString),bundleID:p.sourceAppIdentifier,version:p.sourceAppVersion)
        return hint.valid ? hint : nil
    }
    private static func provenance(_ hint: InboxSource?) -> SourceAppProvenance? {
        guard LibraryAccess.shared.ready, let hint, hint.valid, let repo=Storage.shared.getSources().first(where:{
            digest($0.objectID.uriRepresentation().absoluteString)==hint.repositoryKey
        }), let url=repo.sourceURL else { return nil }
        return SourceAppProvenance(sourceRepositoryURL:url,sourceRepositoryIdentifier:repo.identifier,sourceRepositoryName:repo.name,
            sourceAppIdentifier:hint.bundleID,sourceAppName:nil,sourceAppVersion:hint.version,sourceAppVersionDate:nil,sourceAppDownloadURL:nil)
    }

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.sessionSendsLaunchEvents = true; config.isDiscretionary = false
        // HTTP/1.1 independent downloads only. Never fan one request into ranges or
        // replace a live session when resources change. H2/H3 multiplexing remains OS-owned.
        config.httpMaximumConnectionsPerHost = DownloadSessionBudget.http1Ceiling(configured:config.httpMaximumConnectionsPerHost,
            roomy:!FeatherMemoryBudget.current().constrained, cores:ProcessInfo.processInfo.activeProcessorCount)
        // Durable rename/fsync happens here before the temporary URL expires; never on the UI thread.
        let q=OperationQueue()
        q.name="Feather.background-transfer.events"; q.maxConcurrentOperationCount=1; q.qualityOfService = .utility
        systemSession = URLSession(configuration:config,delegate:self,delegateQueue:q)
        systemSession.getAllTasks { tasks in
            DispatchQueue.main.async {
                for case let task as URLSessionDownloadTask in tasks { _ = self.reconnect(task) }
                self.noteActivityInventory(tasks)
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
    /// Passive, non-authorizing evidence from an inventory the app already
    /// requested. Never call resume/reconnect for the sake of the Activity.
    private func noteActivityInventory(_ tasks: [URLSessionTask]) {
        let center=JobCenter.shared
        guard !center.persistenceUnavailable else {
            if activityTransferInventory != nil {activityTransferInventory=nil}
            return
        }
        var matched:[UUID:Int]=[:],ambiguous=Set<UUID>()
        let connected=Dictionary(grouping:downloads.compactMap { dl -> (Int,UUID)? in
            guard let task=dl.task else{return nil}
            return (task.taskIdentifier,dl.jobID)
        },by:{ $0.0 })
        for case let task as URLSessionDownloadTask in tasks {
            guard task.state == .running, let token=Self.token(task),
                  center.priorSystemTransferIDs.contains(token.identity.jobID),
                  let rows=connected[task.taskIdentifier],rows.count==1,rows[0].1==token.identity.jobID
            else {continue}
            let id=token.identity.jobID
            if matched[id] != nil { ambiguous.insert(id) }
            matched[id]=token.generation
        }
        for id in ambiguous { matched.removeValue(forKey:id) }
        if activityTransferInventory != matched {activityTransferInventory=matched}
    }
    private func reconnect(_ task: URLSessionDownloadTask) -> Download? {
        guard let token=Self.token(task) else{return nil}
        let key=token.identity
        guard let row=JobCenter.shared.jobs.first(where:{$0.id==key.jobID}), (row.downloadRetryCount ?? 0)==token.generation,
              row.awaitingSystemTransfer==true,[JobStatus.running,.interrupted].contains(row.status) else{return nil}
        if let dl=downloads.first(where:{$0.task?.taskIdentifier==task.taskIdentifier}) { return dl }
        guard !processing.contains(key.jobID) else{return nil}
        let source=task.originalRequest?.url ?? task.currentRequest?.url ?? URL(fileURLWithPath:"/Download.ipa")
        let download=Download(id:key.rowKey,jobID:key.jobID,url:source,sourceProvenance:Self.provenance(key.source))
        download.rowKey=key.rowKey; download.manual=key.manual; download.task=task
        guard JobCenter.shared.restoreTransfer(key.jobID,title:"Download",onCancel:{ [weak self] in self?.cancelTransfer(download) }) else { return nil }
        if let clean=try? JSONEncoder().encode(token) { task.taskDescription=String(data:clean,encoding:.utf8) }
        downloads.append(download)
        if token.generation>0,task.state == .suspended {
            // The process can die after reserving the generation but before calling resume().
            if let end=row.downloadRetryDeadline,end<Date() { JobCenter.shared.fail(key.jobID,message:"Retry window expired.",reason:.transferExpired);task.cancel();forget(key.jobID);return nil }
            task.resume()
        }
        return download
    }
    func startDownload(from url: URL, id: String = UUID().uuidString, sourceProvenance: SourceAppProvenance? = nil) -> Download {
        let rowKey=Self.digest(id)
        if let d=downloads.first(where:{$0.url==url && ($0.rowKey==rowKey || $0.sourceProvenance==sourceProvenance)}) { return d }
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
        retryProbes.removeValue(forKey:dl.jobID)?.cancel()
        dl.task?.cancel()
        Task.detached(priority:.utility) { try? DownloadInbox.shared.revoke(dl.jobID) }
        downloads.removeAll { $0.jobID == dl.jobID }
    }
    func revokeDormant(_ id:UUID) {
        retryProbes.removeValue(forKey:id)?.cancel()
        systemSession.getAllTasks { tasks in
            for task in tasks where Self.token(task)?.identity.jobID==id { task.cancel() }
        }
        Task.detached(priority:.utility){try? DownloadInbox.shared.revoke(id)}
        downloads.removeAll{$0.jobID==id}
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
        importArchive(dl, source: url) { _ in }
    }

    /// Local picker feedback must observe completion, not just task creation.
    func importArchive(_ dl: Download, source: URL? = nil, completion: @escaping @MainActor (Error?) -> Void) {
        FR.handlePackageFile(source ?? dl.url, download: dl) { error in
            Task { @MainActor in
                self.downloads.removeAll { $0.jobID == dl.jobID }
                if error != nil { UINotificationFeedbackGenerator().notificationOccurred(.error) }
                completion(error)
            }
        }
    }
    private func discard(_ id:UUID) { Task.detached(priority:.utility) { try? DownloadInbox.shared.discard(id) } }

    func libraryBecameAvailable() { recoverForeground() }

    private func recoverForeground() {
        guard LibraryAccess.shared.ready, UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable, !scanInProgress else { return }
        guard JobCenter.shared.reconcileJournalAfterUnlock() else { return }
        scanInProgress=true
        Task {
            defer { scanInProgress=false }
            do {
                let list=try await Task.detached(priority:.utility) { try DownloadInbox.shared.scan() }.value
                guard UIApplication.shared.applicationState == .active else { return }
                for (id,gen) in list.expiredGenerations {markExpired(id,generation:gen)}
                let readyIDs=Set(list.ready.map{$0.identity.jobID})
                systemSession.getAllTasks { tasks in
                    let ids=Set(tasks.compactMap{Self.token($0)?.identity.jobID})
                    DispatchQueue.main.async {
                        guard UIApplication.shared.applicationState == .active,UIApplication.shared.isProtectedDataAvailable else{return}
                        self.noteActivityInventory(tasks) // reuse existing query after protected journal becomes readable.
                        for row in JobCenter.shared.jobs where !ids.contains(row.id) && !readyIDs.contains(row.id) &&
                            !self.processing.contains(row.id) && !self.fresh.values.contains(where:{$0.identity.jobID==row.id}) {
                            JobCenter.shared.noteDetachedRetry(row.id)
                        }
                    }
                }
                for receipt in list.ready where !fresh.values.contains(where:{$0.identity.jobID==receipt.identity.jobID}) {
                    begin(receipt, trigger: .foreground)
                }
            } catch {
                // Never infer absence from a locked/inaccessible inbox. Reconcile on next foreground/unlock.
            }
        }
    }
    func observeExpiredInbox(_ generations: [UUID:Int]) {
        for (id, gen) in generations { markExpired(id, generation:gen) }
    }

    private func markExpired(_ id:UUID,generation:Int) {
        let jobs=JobCenter.shared
        guard let row=jobs.jobs.first(where:{$0.id==id}), (row.downloadRetryCount ?? 0)==generation,
              !downloads.contains(where:{$0.jobID==id && $0.task != nil}) else{return}
        guard !processing.contains(id) else { return }
        jobs.expiredInbox(id, generation:generation)
    }
    /// A person explicitly requested this **one** interrupted import. Do not authorize another
    /// item on an incidental scene activation or network callback.
    func resumeReceivedImport(_ id: UUID) {
        guard LibraryAccess.shared.ready, JobCenter.shared.jobs.first(where: { $0.id == id })?.requiresInboxConsent == true else { return }
        Task {
            guard UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable,
                  let scan = try? await Task.detached(priority:.utility, operation: { try DownloadInbox.shared.scan() }).value else { return }
            for (expired,gen) in scan.expiredGenerations { markExpired(expired,generation:gen) }
            guard let receipt = scan.ready.first(where: { $0.identity.jobID == id }) else { return }
            begin(receipt, trigger:.userResume)
        }
    }

    /// Park a live, fully accepted transfer. The delegate completion remains independent from
    /// our local compute. A denial, a locked store or lack of BGProcessing support does not
    /// grant permission to process in the network wake or to discard the received copy.
    private func received(_ receipt: InboxReceipt) {
        if LibraryAccess.shared.ready && UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable {
            begin(receipt, trigger:.foreground)
            return
        }
        let id = receipt.identity.jobID
        if JobCenter.shared.parkInbox(id, generation:receipt.generation ?? 0, receivedBytes:receipt.bytes, onCancel:{ [weak self] in
            self?.revokeDormant(id)
        }) {
            downloads.first(where: { $0.jobID == id })?.task = nil
            #if os(iOS) && !targetEnvironment(macCatalyst)
            InboxProcessingScheduler.shared.request()
            #endif
        }
    }

    @discardableResult
    func begin(_ receipt:InboxReceipt, trigger:InboxTrigger, completion: ((Bool) -> Void)? = nil) -> Bool {
        let key=receipt.identity, id=key.jobID, jobs=JobCenter.shared
        guard LibraryAccess.shared.ready, !processing.contains(id), UIApplication.shared.isProtectedDataAvailable,
              trigger == .scheduled || UIApplication.shared.applicationState == .active else { return false }
        jobs.bootstrap()
        // Never discard by old UUID alone when a stale delegate/scan races a newer generation.
        guard let old=jobs.jobs.first(where:{$0.id==id}), (old.downloadRetryCount ?? 0)==(receipt.generation ?? 0) else { return false }
        if [.failed,.cancelled,.succeeded,.handedOff].contains(old.status) {
            // A crash after a library-row commit can leave its sole input here.
            // A terminal bit alone cannot attest that this publication still exists.
            if old.status == .cancelled || receipt.publication == nil { discard(id) }
            return false // unidentified remains bounded by the normal inbox TTL
        }
        let validationSignal=TransferCancellation()
        guard jobs.restoreInbox(id,trigger:trigger,generation:receipt.generation ?? 0,receivedBytes:receipt.bytes,onCancel:{
            validationSignal.cancel()
            if jobs.jobs.first(where:{$0.id==id})?.status == .cancelled {
                Task.detached(priority:.utility) { try? DownloadInbox.shared.revoke(id) }
            }
        }) else { return false }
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
        jobs.requestProcessingTime(id, scheduled:trigger == .scheduled)
        Task {
            defer { completion?(jobs.jobs.first(where: { $0.id == id })?.status == .succeeded) }
            do {
                // Critical crash window: Core Data committed but the app hadn't acknowledged the inbox.
                if let publication=receipt.publication, let committedID=try await LibraryPayload.committedImportIdentifier(publication,storage:.shared) {
                    // Cross-process post-commit verification can stream a large version too.
                    // It participates in the same bounded IO scheduler as ordinary imports.
                    try await jobs.acquire(id,resource:.io)
                    defer { jobs.release(id) }
                    try jobs.checkRunning(id)
                    jobs.progress(id,stage:"Reading")
                    let ownership = try LegacyVersionLease.acquire([publication])
                    defer { ownership.release() }
                    guard try BundleSnapshots.shared.versionExistsForWrite(publication) else { throw JobIssue(reason:.libraryUnavailable) }
                    let seal=try await BundleSnapshots.shared.validate(version:publication,cancelled:{ validationSignal.isCancelled })
                    let identifier=try await SnapshotProjection.verifyPublishedInfo(store:BundleSnapshots.shared.root,id:publication,
                        generation:seal,projection:LibraryPayload.projection(publication),cancelled:{ validationSignal.isCancelled })
                    try jobs.checkRunning(id)
                    guard identifier == committedID,
                          try await LibraryPayload.committedImportIdentifier(publication,storage:.shared) == committedID,
                          LibraryAccess.shared.ready,UIApplication.shared.isProtectedDataAvailable
                    else { throw JobIssue(reason:.libraryUnavailable) }
                    // The authoritative row and its sealed replacement have passed. Finish
                    // before releasing the exact receipt; an acknowledgement storage error
                    // may leave bounded redundant bytes, never an unverified deletion.
                    try jobs.checkRunning(id)
                    jobs.finish(id)
                    await Task.detached(priority:.utility) { try? DownloadInbox.shared.acknowledge(receipt) }.value
                    forget(id); return
                }
                let claim=try await Task.detached(priority:.utility) { try DownloadInbox.shared.claim(receipt) }.value
                guard jobs.jobs.first(where:{$0.id==id})?.status == .running else {
                    let keep=jobs.jobs.first(where:{$0.id==id})?.status == .interrupted
                    await Task.detached(priority:.utility) { try? DownloadInbox.shared.release(claim,retain:keep) }.value
                    forget(id); return
                }
                dl.inboxVersionID=claim.receipt.publication
                let failed: Bool = await withCheckedContinuation { continuation in
                    FR.handlePackageFile(claim.file,download:dl) { error in continuation.resume(returning:error != nil) }
                }
                let state=jobs.jobs.first(where:{$0.id==id})?.status
                // The worker really returned. Don't drop a lease or complete a deferred grant
                // early merely because its UI disappeared. Only an interrupted attempt is resumable.
                await Task.detached(priority:.utility) { try? DownloadInbox.shared.release(claim,retain:state == .interrupted) }.value
                forget(id)
                if failed && state == .failed && UIApplication.shared.applicationState == .active {
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
            } catch {
                // Inability to inspect the library or claim a protected receipt is not proof the
                // input vanished. Keep it for a later unlocked foreground instead of redownloading.
                jobs.setCancellation(id,handler:nil)
                let reason = DiagnosticReason.failure(error)
                jobs.interrupt(id,message:DiagnosticReason.inboxUnavailable.summary,reason:reason == .workerFailed ? .inboxUnavailable : reason)
                forget(id)
            }
        }
        return true
    }
    /// Reserve once before dispatch. A delayed background task remains OS-owned across suspension.
    /// Never schedule signing, importing or device installation here.
    private func retry(_ task:URLSessionDownloadTask,http:HTTPURLResponse?,error:NSError?)->Bool {
        guard let token=Self.token(task),let dl=reconnect(task), let current=JobCenter.shared.jobs.first(where:{$0.id==dl.jobID}),
              let original=task.originalRequest,let url=original.url, ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              (original.httpMethod ?? "GET")=="GET",original.httpBody==nil,original.httpBodyStream==nil else{return false}
        let transient=DownloadRetry.transient(status:error==nil ? http?.statusCode:nil,error:error)
        guard transient else{return false}
        let decision=DownloadRetry.plan(previous:token.generation,deadline:current.downloadRetryDeadline,transient:transient,
            retryAfter:http?.value(forHTTPHeaderField:"Retry-After"),now:Date(),jitter:Double.random(in:0...1))
        guard case .scheduled(let due,let deadline)=decision else {
            JobCenter.shared.fail(dl.jobID,message:"Automatic retry limit reached. Select the source to try again.",reason:.downloadRetriesEnded)
            forget(dl.jobID);return true
        }
        let key=dl.jobID
        guard JobCenter.shared.reserveDownloadRetry(key,previous:token.generation,due:due,deadline:deadline) else{return false}
        dl.progress=0;dl.bytesDownloaded=0;dl.totalBytes=0
        var base=original
        base.setValue(nil,forHTTPHeaderField:"Range");base.setValue(nil,forHTTPHeaderField:"If-Range")
        // A response to an HTTP error page is NOT a representation validator.
        let representation=http.flatMap { [200,206].contains($0.statusCode) && $0.url==url ? $0:nil }
        let tag=representation.flatMap{DownloadRetry.strongTag($0.value(forHTTPHeaderField:"ETag"))}
        let known=representation.flatMap(Self.fingerprint) ?? token.validator
        if let tag {base.setValue(tag,forHTTPHeaderField:"If-Match")}
        let opaque=error?.userInfo["NSURLSessionDownloadTaskResumeData"] as? Data
        let next=DownloadRetryToken(identity:token.identity,generation:token.generation+1,validator:known)
        func dispatch(_ resume:Data?) {
            guard let row=JobCenter.shared.jobs.first(where:{$0.id==key}),row.status == .running,row.awaitingSystemTransfer==true,row.downloadRetryCount==next.generation else{return}
            guard Date()<=deadline else {JobCenter.shared.fail(key,message:"Retry window expired.",reason:.downloadRetriesEnded);forget(key);return}
            guard let payload=try? JSONEncoder().encode(next) else{return}
            let t:URLSessionDownloadTask
            if let resume {t=systemSession.downloadTask(withResumeData:resume)}
            else {t=systemSession.downloadTask(with:base)} // fresh full GET; never manually splice an offset
            t.taskDescription=String(decoding:payload,as:UTF8.self);t.earliestBeginDate=due
            dl.task=t;t.resume()
        }
        // Use Apple-provided opaque data only after positively checking the same HTTPS resource,
        // strong ETag and full representation length. Never decode or persist it in our app.
        if UIApplication.shared.applicationState == .active, url.scheme?.lowercased()=="https",let opaque,!opaque.isEmpty,
           opaque.count<=512<<10, let tag,let known {
            retryProbes[key]=Task { @MainActor in
                let outcome=await RetryOriginProbe.check(url:url,tag:tag,length:known.length)
                retryProbes.removeValue(forKey:key)
                guard !Task.isCancelled else{return}
                if case .changed=outcome {JobCenter.shared.fail(key,message:"The source changed; select it again.",reason:.sourceChanged);forget(key);return}
                if case .same=outcome {dispatch(opaque)} else {dispatch(nil)}
            }
        } else {dispatch(nil)}
        return true
    }
    private func forget(_ id:UUID) { processing.remove(id); revokedIDs.remove(id); downloads.removeAll { $0.jobID==id } }
    func resumeEvents(_ completion:@escaping ()->Void) { completionGate.accept(completion) }
}

extension DownloadManager: URLSessionDownloadDelegate {
    private func display(_ sample: ProgressSample) {
        // Revalidate the live job/generation after crossing the actor boundary;
        // a delayed UI sample is never permission to restart an old transfer.
        guard let d = reconnect(sample.task), !processing.contains(d.jobID) else { return }
        d.bytesDownloaded = sample.done; d.totalBytes = sample.total
        if sample.total > 0 { d.progress = min(1, Double(sample.done) / Double(sample.total)) }
        JobCenter.shared.progress(d.jobID, stage: "Downloading", current: sample.done,
                                  total: sample.total > 0 ? sample.total : nil, unit: .bytes)
    }
    nonisolated func urlSession(_ session:URLSession,downloadTask task:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        if let last = progressMailbox.take(task.taskIdentifier) {
            DispatchQueue.main.async { self.display(last) }
        }
        guard let token=Self.token(task) else{return}
        let key=token.identity
        // The session's delegate is serial and never the main queue. Before taking an OS temp,
        // discard superseded/cancelled deliveries. A pre-unlock journal is reconciled after unlock.
        let admitted=DispatchQueue.main.sync { ()->Bool in
            if JobCenter.shared.persistenceUnavailable {return true}
            guard let row=JobCenter.shared.jobs.first(where:{$0.id==key.jobID}) else{return false}
            return (row.downloadRetryCount ?? 0)==token.generation && [.running,.interrupted].contains(row.status)
        }
        guard admitted else{return}
        do {
            guard let http=task.response as? HTTPURLResponse else { throw InboxError.partialTransfer }
            if DownloadRetry.transient(status:http.statusCode,error:nil) {
                DispatchQueue.main.async {
                    self.completionGate.event()
                    if !self.retry(task,http:http,error:nil),self.reconnect(task) != nil {
                        JobCenter.shared.fail(key.jobID,message:"Download could not be retried.",reason:.transportFailure);self.forget(key.jobID)
                    }
                }
                return
            }
            if let guardValue=token.validator,[200,206,412].contains(http.statusCode),Self.fingerprint(http) != guardValue {throw RetrySourceChanged()}
            if http.statusCode==206,token.validator==nil,let range=http.value(forHTTPHeaderField:"Content-Range"),!range.hasPrefix("bytes 0-") {
                let requested=DownloadRetry.strongTag(task.currentRequest?.value(forHTTPHeaderField:"If-Range"))
                guard let requested,requested==DownloadRetry.strongTag(http.value(forHTTPHeaderField:"ETag")) else{throw RetrySourceChanged()}
            }
            guard [200,206].contains(http.statusCode) else {throw RetryHTTPRejected()}
            let response=TransferResponse(http:http)
            let receipt=try DownloadInbox.shared.receive(systemFile:location,identity:key,response:response,generation:token.generation) { expired in
                DispatchQueue.main.async {
                    for (id,gen) in expired {self.markExpired(id,generation:gen)}
                }
            }
            DispatchQueue.main.async { self.completionGate.event(); self.fresh[task.taskIdentifier]=receipt }
        } catch {
            // A UUID collision/late duplicate is not authority to fail or remove an existing import.
            if (error as? InboxError) == .conflict { return }
            DispatchQueue.main.async {
                self.completionGate.event()
                guard !self.processing.contains(key.jobID) else { return }
                if self.reconnect(task) != nil { JobCenter.shared.stopWithError(key.jobID,error); self.forget(key.jobID); self.discard(key.jobID) }
            }
        }
    }
    nonisolated func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didWriteData bytesWritten:Int64,
                                totalBytesWritten:Int64,totalBytesExpectedToWrite total:Int64) {
        let action = progressMailbox.offer(
            ProgressSample(task: downloadTask, done: totalBytesWritten, total: total),
            for: downloadTask.taskIdentifier)
        if action.signal { DispatchQueue.main.async { self.completionGate.event() } }
        if action.arm {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(125)) {
                for sample in self.progressMailbox.takeTimer() { self.display(sample) }
            }
        }
    }
    nonisolated func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard let task=task as? URLSessionDownloadTask else { return }
        let last = progressMailbox.take(task.taskIdentifier)
        guard let key=Self.decode(task) else { return }
        DispatchQueue.main.async {
            if let last { self.display(last) }
            self.completionGate.event()
            let receipt=self.fresh.removeValue(forKey:task.taskIdentifier)
            if let token=Self.token(task),let row=JobCenter.shared.jobs.first(where:{$0.id==key.jobID}),
               (row.downloadRetryCount ?? 0) != token.generation {return}
            guard let error else {
                if let receipt { self.received(receipt) }
                return
            }
            guard !self.processing.contains(key.jobID) else { return }
            if self.retry(task,http:task.response as? HTTPURLResponse,error:error as NSError) {return}
            guard let dl=self.reconnect(task) else {
                if receipt != nil { self.discard(key.jobID) }
                return
            }
            JobCenter.shared.stopWithError(dl.jobID,error)
            self.forget(dl.jobID); self.discard(dl.jobID)
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session:URLSession) {
        // Serial delegate ordering means all temporary files were durably accepted (or reported failed).
        // There is deliberately no dependency on hashing, extracting, indexing, or importing an IPA.
        let last = progressMailbox.finishEventCycle()
        DispatchQueue.main.async {
            for sample in last { self.display(sample) }
            self.completionGate.drained()
        }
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

private struct RetrySourceChanged:DiagnosticReasonProviding { let diagnosticReason:DiagnosticReason = .sourceChanged }
private final class RetryOriginProbe:NSObject,URLSessionTaskDelegate {
    static func check(url:URL,tag:String,length:Int64) async ->DownloadRetry.Probe {
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil;config.urlCredentialStorage=nil;config.httpCookieStorage=nil
        config.timeoutIntervalForRequest=3;config.timeoutIntervalForResource=4
        let session=URLSession(configuration:config,delegate:RetryOriginProbe(),delegateQueue:nil)
        defer {session.invalidateAndCancel()}
        var request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:3)
        request.httpMethod="HEAD";request.setValue(tag,forHTTPHeaderField:"If-Match")
        #if canImport(Darwin)
        // Header-only verification; do not accumulate an unexpected response body.
        guard let (_,response)=try? await session.bytes(for:request) else{return .unknown}
        #else
        guard let (_,response)=try? await session.data(for:request) else{return .unknown}
        #endif
        return DownloadRetry.probe(response as? HTTPURLResponse,url:url,tag:tag,length:length)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void){completionHandler(nil)}
}

private struct RetryHTTPRejected:DiagnosticReasonProviding {let diagnosticReason:DiagnosticReason = .downloadRejected}
