// Explicit single-use Files authority. No bookmark, original URL, path, receipt or
// private metadata is written to a log, defaults, the library or a restart journal.
import Foundation
import Darwin
import CryptoKit

private final class ExternalScopeStop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    let coordinator = NSFileCoordinator(filePresenter:nil)
    func stop() { lock.lock(); stopped = true; lock.unlock(); coordinator.cancel() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

private final class ExternalScanObserver: @unchecked Sendable {
    let stop: ExternalScopeStop
    let samples: ByteSampleGate
    init(_ stop:ExternalScopeStop,_ samples:ByteSampleGate) { self.stop=stop;self.samples=samples }
}

@MainActor private final class ExternalInspectionJob {
    let id: UUID
    nonisolated let samples: ByteSampleGate
    private let jobs=JobCenter.shared
    private var lane=false
    init(stop:ExternalScopeStop) {
        let key=UUID();id=key
        samples=ByteSampleGate { current,_ in
            JobCenter.shared.progress(key,stage:TaskPhase.inspectingFolder.rawValue,
                                      current:current,total:nil,unit:.items)
        }
        jobs.start(.importApp,title:"",stage:TaskPhase.inspectingFolder.rawValue,id:key,
                   presentationPurpose:.folderInspection) { stop.stop() }
    }
    func acquire() async throws {
        try await jobs.acquire(id,resource:.io);lane=true
        try jobs.checkRunning(id)
        jobs.progress(id,stage:TaskPhase.inspectingFolder.rawValue)
    }
    private func release() { if lane { lane=false;jobs.release(id) } }
    func succeed() throws {
        samples.finish();try jobs.checkRunning(id)
        jobs.finish(id);release()
    }
    func fail(_ error:Error)->Error {
        samples.finish()
        let issue=jobs.stopWithError(id,error);release()
        if issue.reason == .userCancelled { return CancellationError() }
        if let exact=error as? ExternalAppError,issue.reason==exact.diagnosticReason { return exact }
        return issue
    }
    func cancel() { jobs.cancelRunning(id) }
}

extension ExternalAppError: DiagnosticReasonProviding {
    var diagnosticReason:DiagnosticReason {
        switch self {
        case .select,.unsupported,.protectedContent,.filename:return .packageLayout
        case .changed:return .sourceChanged
        case .bundleMetadata:return .invalidInfo
        case .executable:return .missingExecutable
        case .directSigningMaterials:return .signatureNotDetected
        }
    }
}

final class ExternalAppSource: @unchecked Sendable {
    let tree: OpaquePointer
    let inspection: ExternalAppInspection
    let selection: ExternalAppSelection
    var name: String { inspection.name }
    var logicalBytes: Int64 { inspection.logicalBytes }
    private let release: DispatchSemaphore
    // Bound even Jobs which are still waiting for I/O admission. Never use an
    // unbounded thread pool or leave a security scope open while a picker is idle.
    private static let slots = DispatchSemaphore(value: 2)

    private init(_ tree: OpaquePointer, _ info: ExternalAppInspection, _ selection: ExternalAppSelection,
                 _ release: DispatchSemaphore) {
        self.tree=tree; inspection=info; self.selection=selection; self.release=release
    }
    deinit { fe_app_tree_close(tree); release.signal() }

    /// Selection and generation validation can cross many files. Propagate
    /// the actual job signal rather than holding a provider lease after cancel.
    func validate(signal: TransferCancellation) throws {
        try signal.check()
        let rc = withExtendedLifetime(signal) {
            fe_app_tree_validate(tree, { raw in
                guard let raw else { return 1 }
                return Unmanaged<TransferCancellation>.fromOpaque(raw).takeUnretainedValue().isCancelled ? 1 : 0
            }, Unmanaged.passUnretained(signal).toOpaque())
        }
        if rc == ECANCELED { throw CancellationError() }
        guard rc == 0 else { throw ExternalAppError.changed }
        try signal.check()
    }

    fileprivate static func open(url:URL, expected:ExternalAppSelection? = nil) async throws -> ExternalAppSource {
        guard url.isFileURL else { throw ExternalAppError.select }
        let stop=ExternalScopeStop()
        let job=await ExternalInspectionJob(stop:stop)
        return try await withTaskCancellationHandler {
            do {
                try await job.acquire()
                try Task.checkCancellation()
                let value=try await coordinated(url:url,expected:expected,
                    observer:ExternalScanObserver(stop,job.samples))
                try Task.checkCancellation()
                try await job.succeed()
                return value
            } catch { let issue=await job.fail(error);throw issue }
        } onCancel: { stop.stop();Task { @MainActor in job.cancel() } }
    }
    private static func coordinated(url:URL,expected:ExternalAppSelection?,observer:ExternalScanObserver) async throws -> ExternalAppSource {
        let stop=observer.stop
        return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos:.utility).async {
                    guard Self.slots.wait(timeout:.now()) == .success else {
                        continuation.resume(throwing:JobIssue(reason:.schedulerCapacity)); return
                    }
                    defer { Self.slots.signal() }
                    guard !stop.cancelled else { continuation.resume(throwing:CancellationError()); return }
                    guard url.startAccessingSecurityScopedResource() else {
                        continuation.resume(throwing:ExternalAppError.changed); return
                    }
                    defer { url.stopAccessingSecurityScopedResource() }
                    var coordinationError: NSError?, accessed=false
                    stop.coordinator.coordinate(readingItemAt:url,options:.withoutChanges,error:&coordinationError) { readable in
                        accessed=true
                        var tree: OpaquePointer?
                        do {
                            let bookmark: Data
                            if let expected { bookmark = expected.bookmark }
                            else { bookmark = try url.bookmarkData(options:.minimalBookmark, includingResourceValuesForKeys:nil, relativeTo:nil) }
                            guard bookmark.count <= 256<<10 else { throw ExternalAppError.changed }
                            let rc = withExtendedLifetime(observer) {
                                readable.withUnsafeFileSystemRepresentation { path in
                                fe_app_tree_select_reporting(path,&tree,{ p in
                                    guard let p else { return 1 }
                                    return Unmanaged<ExternalScanObserver>.fromOpaque(p).takeUnretainedValue().stop.cancelled ? 1 : 0
                                },{ p,admitted,total in
                                    guard let p,total == -1 else {return}
                                    Unmanaged<ExternalScanObserver>.fromOpaque(p).takeUnretainedValue().samples.offer(admitted,total)
                                },Unmanaged.passUnretained(observer).toOpaque())
                                }
                            }
                            guard rc != ECANCELED else { throw CancellationError() }
                            guard rc == 0, let handle=tree else {
                                if expected != nil || [ESTALE,EACCES,EPERM,ENODEV,EIO].contains(rc) { throw ExternalAppError.changed }
                                if rc == EILSEQ { throw ExternalAppError.filename }
                                if [ENOENT,ENOTDIR,EEXIST].contains(rc) { throw ExternalAppError.select }
                                throw ExternalAppError.unsupported
                            }
                            let info = try ExternalAppInspection.inspect(handle,cancelled:{ stop.cancelled })
                            let location = Data(SHA256.hash(data: Data(url.path.utf8)))
                            if let expected {
                                guard expected.location == location, expected.inspection.name == info.name,
                                      expected.inspection.generation == info.generation else { throw ExternalAppError.changed }
                            }
                            let selection = ExternalAppSelection(bookmark:bookmark, location:location, inspection:info)
                            let gate = DispatchSemaphore(value:0)
                            guard !stop.cancelled else { throw CancellationError() }
                            tree=nil
                            // No strong source reference on this GCD thread after resume. The worker
                            // releases its last reference when its owned read ends; only then leave
                            // NSFileCoordinator's accessor and balance the system scope.
                            continuation.resume(returning:ExternalAppSource(handle,info,selection,gate))
                            gate.wait()
                        } catch {
                            if let tree { fe_app_tree_close(tree) }
                            if expected != nil && !(error is CancellationError) {
                                continuation.resume(throwing:ExternalAppError.changed)
                            } else { continuation.resume(throwing:error) }
                        }
                    }
                    if !accessed { continuation.resume(throwing:stop.cancelled ? CancellationError() as Error : ExternalAppError.changed) }
                }
        }
    }
}

struct ExternalAppSelection: Sendable {
    fileprivate let bookmark: Data
    fileprivate let location: Data
    let inspection: ExternalAppInspection
    static func pick(_ url:URL) async throws -> Self {
        let source = try await ExternalAppSource.open(url:url)
        return source.selection // release scope and pinned descriptors; do not hold them across user decisions
    }
    func reopen() async throws -> ExternalAppSource {
        let bookmark=self.bookmark
        let url: URL = try await Task.detached(priority:.utility) {
            var stale=false
            guard let url=try? URL(resolvingBookmarkData:bookmark,options:[],relativeTo:nil,bookmarkDataIsStale:&stale),
                  !stale, url.isFileURL else { throw ExternalAppError.changed }
            return url
        }.value
        try Task.checkCancellation()
        return try await ExternalAppSource.open(url:url,expected:self)
    }
}
