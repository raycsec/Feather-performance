// Private unpublished stage uses the SAME descriptor-based capture/audit and
// verified materializer as library versions, never FileManager.copyItem from Files.
import Foundation

enum LegacySnapshotIO {
    typealias Cancel = @Sendable () -> Bool
    typealias Progress = @Sendable (Int64,Int64) -> Void
    struct Result: Sendable { let name:String, seal:String }
    static func utility<T:Sendable>(_ operation:@escaping @Sendable ()throws->T) async throws->T {
        let worker=Task.detached(priority:.utility,operation:operation)
        return try await withTaskCancellationHandler(operation:{try await worker.value},onCancel:{worker.cancel()})
    }
    private final class Probe {
        let cancel:Cancel, progress:Progress
        init(_ c:@escaping Cancel,_ p:@escaping Progress){cancel=c;progress=p}
    }
    static func operate(store:URL,id:UUID,source:LegacyLibraryAnchor?=nil,into:URL?=nil,
                        policy:Int=0,cancelled:@escaping Cancel={false},progress:@escaping Progress={_,_ in}) async throws -> Result {
        let task=Task.detached(priority:.utility) {
            let probe=Probe(cancelled,progress), uid=id.uuidString.lowercased()
            var stats=FSSnapshotStats()
            let ck:@convention(c)(UnsafeMutableRawPointer?)->Int32 = { ptr in
                guard let ptr else {return 1}
                return (Task.isCancelled || Unmanaged<Probe>.fromOpaque(ptr).takeUnretainedValue().cancel()) ? 1 : 0
            }
            let pg:@convention(c)(UnsafeMutableRawPointer?,Int64,Int64)->Void = { ptr,d,t in
                if let ptr { Unmanaged<Probe>.fromOpaque(ptr).takeUnretainedValue().progress(d,t) }
            }
            if let source {try source.verify()}
            let rc=withExtendedLifetime(probe) {
                let ctx=Unmanaged.passUnretained(probe).toOpaque()
                if let input=source {
                    return fs_snapshot_capture_at(store.path,uid,input.fd,input.name,Int32(policy),ck,pg,ctx,&stats)
                }
                return fs_snapshot(Int32(into == nil ? FS_VALIDATE : FS_RESTORE),store.path,uid,into?.path,ck,pg,ctx,&stats)
            }
            if rc==ECANCELED { throw CancellationError() }
            guard rc==0 else {throw NSError(domain:NSPOSIXErrorDomain,code:Int(rc))}
            if let source {try source.verify()}
            return Result(name:withUnsafeBytes(of:&stats.app_name){String(decoding:$0.prefix{$0 != 0},as:UTF8.self)},
                          seal:withUnsafeBytes(of:&stats.manifest_sha256){String(decoding:$0.prefix{$0 != 0},as:UTF8.self)})
        }
        return try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
    }
    static func stage(_ source:LegacyLibraryAnchor,into dest:URL,cancelled:@escaping Cancel,progress:@escaping Progress) async throws -> URL {
        // Caller owns this exclusively private per-attempt destination; its launch sweeper
        // owns leftovers after process death. Never reuse, resolve or delete a Files path.
        let tmp=dest.appendingPathComponent(".legacy-snapshot-"+UUID().uuidString,isDirectory:true), id=UUID()
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:false)
        defer {try? FileManager.default.removeItem(at:tmp)}
        _=try await operate(store:tmp,id:id,source:source,cancelled:cancelled,progress:progress)
        let done=try await operate(store:tmp,id:id,into:dest,cancelled:cancelled,progress:progress)
        return dest.appendingPathComponent(done.name,isDirectory:true)
    }
}
