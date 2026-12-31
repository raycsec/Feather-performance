// A persistent Files directory import uses the same immutable snapshot store,
// bounded display projection, pending marker and database as a normal IPA.
// No archive creation, extracted private tree or source bookmark is needed.
import Foundation
import CoreData

enum ExternalAppImport {
    private final class Progress: @unchecked Sendable {
        let stopped: @Sendable () -> Bool
        let sample: @Sendable (Int64, Int64) -> Void
        init(_ stop: @escaping @Sendable () -> Bool, _ sample: @escaping @Sendable (Int64, Int64) -> Void) {
            self.stopped = stop; self.sample = sample
        }
    }
    private static func capture(_ source: ExternalAppSource, version: UUID,
                                cancelled: @escaping @Sendable () -> Bool,
                                progress: @escaping @Sendable (Int64,Int64)->Void) throws -> BundleSnapshotStats {
        let root = BundleSnapshots.shared.root
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        let callbacks = Progress(cancelled, progress)
        var stats = FSSnapshotStats()
        let rc = withExtendedLifetime(callbacks) {
            let ctx = Unmanaged.passUnretained(callbacks).toOpaque()
            let stop: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { raw in
                guard let raw else { return 1 }
                return Unmanaged<Progress>.fromOpaque(raw).takeUnretainedValue().stopped() ? 1 : 0
            }
            // Review every admitted regular member for undeclared encrypted
            // Mach-O, not merely CFBundleExecutable paths. No decryption.
            let admission=fe_run_check_unencrypted(source.tree,stop,ctx)
            if admission != 0 { return admission == EBADMSG ? ENOTSUP : admission }
            return fs_snapshot_capture_external(root.path,version.uuidString.lowercased(),source.tree,
                Int32(BundleSnapshotEncodingPolicy.effectiveValue),stop, { ctx,done,total in
                    guard let ctx else { return }
                    Unmanaged<Progress>.fromOpaque(ctx).takeUnretainedValue().sample(done,total)
                },ctx,&stats)
        }
        if rc == ECANCELED { throw CancellationError() }
        if rc == ESTALE { throw JobIssue(reason:.sourceChanged) }
        if rc == ENOTSUP || rc == EINVAL { throw JobIssue(reason:.packageLayout) }
        if rc != 0 { throw NSError(domain:NSPOSIXErrorDomain,code:Int(rc)) }
        let seal=withUnsafeBytes(of:&stats.manifest_sha256) {
            String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)
        }
        let name=withUnsafeBytes(of:&stats.app_name) {
            String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)
        }
        return BundleSnapshotStats(logicalBytes:stats.logical_bytes,newPayloadBytes:stats.new_payload_bytes,
            newStoredBytes:stats.new_stored_bytes,entries:stats.entries,manifestBytes:stats.manifest_bytes,
            manifestSHA256:seal,appName:name)
    }

    static func run(_ source: ExternalAppSource, download: Download? = nil,
                    stored: (@MainActor (RouteGeneration)->Void)? = nil,
                    completion: @escaping @MainActor (Result<String,Error>)->Void) {
        Task.detached(priority:.utility) {
            let jobs=await JobCenter.shared, signal=TransferCancellation()
            let id=download?.jobID ?? UUID(), version=download?.inboxVersionID ?? UUID()
            if let download, !download.onlyArchiving {
                await jobs.requestProcessingTime(id)
                await jobs.setCancellation(id) { signal.cancel() }
            } else {
                await jobs.start(.importApp,title:"Import",stage:"Preparing",id:id) { signal.cancel() }
            }
            var failure:Error?, held=false, owned=false, reserved=false, committed=false
            do {
                try await jobs.acquire(id,resource:.io,inputBytes:source.logicalBytes); held=true
                try await jobs.checkRunning(id)
                try LibraryPayload.reserveCapture(version); reserved=true
                let snapshot = try await jobs.measuringBytes(id,stage:.streamingImport) { samples in
                    try await Task.detached(priority:.utility) {
                        try capture(source,version:version,cancelled:{signal.isCancelled},progress:{samples.offer($0,$1)})
                    }.value
                }
                owned=true
                try await jobs.checkRunning(id)
                await jobs.progress(id,stage:TaskPhase.checking.rawValue)
                let view=try await LibraryPayload.publishSnapshotProjection(id:version,appName:snapshot.appName,
                    generation:snapshot.manifestSHA256,cancelled:{signal.isCancelled})
                let metadata=try LibraryAppMetadata.read(view)
                try await jobs.checkRunning(id)
                await jobs.progress(id,stage:"Saving")
                try await MainActor.run {
                    try jobs.checkRunning(id)
                    if signal.isCancelled { throw CancellationError() }
                    jobs.setCancellation(id,handler:nil)
                    let storage=Storage.shared
                    let row=Imported(context:storage.context)
                    row.uuid=version.uuidString; row.date=Date()
                    row.identifier=metadata.identifier; row.name=metadata.displayName
                    row.icon=metadata.icon; row.version=metadata.version
                    do { try storage.context.save() }
                    catch { storage.context.delete(row); throw error }
                }
                // Commit is authoritative; late cancellation/index errors never
                // delete a durable row. The pending marker reconciles on restart.
                committed=true
                LibraryPayload.published(version)
                await stored?(RouteGeneration(version:version,manifest:snapshot.manifestSHA256))
            } catch {
                failure=error
                if reserved && !committed {
                    if owned { try? await LibraryPayload.abort(version) }
                    else { LibraryPayload.preserveUnownedFailure(version,error:error) }
                }
            }
            if held { await jobs.release(id) }
            let finalFailure=failure
            await MainActor.run {
                if let error=finalFailure { completion(.failure(jobs.stopWithError(id,error))) }
                else { jobs.finish(id);completion(.success(version.uuidString)) }
            }
        }
    }
}
