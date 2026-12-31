// The app-owned source retains its scoped/pinned tree and optional signed private
// workspace until every in-flight read exits. Never deletes the external tree.
import Foundation

final class VirtualOTAByteSource: OTAByteSource, @unchecked Sendable {
    private let handle: OpaquePointer
    private let ownedTree: OpaquePointer?
    private let source: ExternalAppSource?
    private let workspace: ExternalRunWorkspace
    private let io = DispatchQueue(label:"Feather.OTA.virtual",qos:.utility)
    let invalidatesOnReadError = true
    let size: Int64

    private final class Probe {
        let cancelled: TransferCancellation
        let progress: @Sendable (Int64,Int64)->Void
        init(_ signal:TransferCancellation,_ progress:@escaping @Sendable(Int64,Int64)->Void) {
            cancelled=signal; self.progress=progress
        }
    }
    init(source:ExternalAppSource, staged:URL?, workspace:ExternalRunWorkspace,
         signal:TransferCancellation, progress:@escaping @Sendable(Int64,Int64)->Void) throws {
        let probe=Probe(signal,progress), ctx=Unmanaged.passUnretained(probe).toOpaque()
        let stop:fe_app_cancel_cb = { p in
            guard let p else {return 1}
            return Unmanaged<Probe>.fromOpaque(p).takeUnretainedValue().cancelled.isCancelled ? 1 : 0
        }
        let sample:fe_app_progress_cb = { p,done,total in
            guard let p else {return}
            Unmanaged<Probe>.fromOpaque(p).takeUnretainedValue().progress(done,total)
        }
        var tree:OpaquePointer?, zip:OpaquePointer?
        var keep=false
        defer { if !keep { if let zip {fe_vzip_close(zip)}; if let tree {fe_app_tree_close(tree)} } }
        try withExtendedLifetime(probe) {
            try Self.check(fe_app_tree_validate(source.tree,stop,ctx))
            if let staged { try Self.check(fe_app_tree_open(staged.path,&tree,stop,ctx)) }
            let active=tree ?? source.tree
            let inspect=try ExternalAppInspection.inspect(active,requireCandidate:true,cancelled:{signal.isCancelled})
            guard inspect.signatureCandidate, inspect.identifier==source.inspection.identifier,
                  inspect.bundleVersion==source.inspection.bundleVersion, !inspect.bundleVersion.isEmpty else {
                throw ExternalAppError.unsupported
            }
            try Self.check(fe_run_check_signed_candidate(active,stop,ctx))
            if let tree { try Self.check(fe_vzip_create_staged(tree,source.tree,stop,sample,ctx,&zip)) }
            else { try Self.check(fe_vzip_create(source.tree,stop,sample,ctx,&zip)) }
            // A staged stream borrows original modes only during index creation.
            if tree != nil {try Self.check(fe_app_tree_validate(source.tree,stop,ctx))}
        }
        guard let zip, fe_vzip_size(zip)>0,fe_vzip_size(zip)<=UInt64(Int64.max) else {throw OTATransportError.unavailable}
        try signal.check()
        // The original is independent if the completed signed tree is a private COW staging.
        self.handle=zip; self.ownedTree=tree; self.source=tree == nil ? source : nil; self.workspace=workspace
        self.size=Int64(fe_vzip_size(zip)); keep=true
    }
    deinit {
        fe_vzip_close(handle)
        if let ownedTree {fe_app_tree_close(ownedTree)}
    }
    private static func check(_ rc:Int32) throws {
        if rc == ECANCELED {throw CancellationError()}
        if rc == ENOTSUP || rc == EBADMSG {throw ExternalAppError.unsupported}
        if rc == ESTALE {throw JobIssue(reason:.sourceChanged)}
        guard rc == 0 else {throw NSError(domain:NSPOSIXErrorDomain,code:Int(rc))}
    }
    func cancel() {fe_vzip_cancel(handle)}
    func validate() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void,Error>) in
            io.async { [self] in
                do { try Self.check(fe_vzip_validate(handle)); c.resume() }
                catch { c.resume(throwing:error) }
            }
        }
    }
    func read(offset:Int64,count:Int) async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            io.async { [self] in
                do {
                    guard offset>=0,count>0,count<=(1<<20) else {throw OTATransportError.invalidRange}
                    var data=Data(count:count)
                    try Self.check(data.withUnsafeMutableBytes {
                        fe_vzip_read(handle,UInt64(offset),$0.baseAddress,count)
                    })
                    c.resume(returning:data)
                } catch {c.resume(throwing:error)}
            }
        }
    }
}
