// Immutable library snapshots share only a private, verified, currently leased
// ZIP. Legacy bundles have no immutable generation and NEVER join this pool.
import Foundation

final class ArchiveHandler: @unchecked Sendable {
    private static let shared = SharedSnapshotIPA(root:FileManager.default.temporaryDirectory) { key, output, progress, cancelled in
        try await SnapshotIPA.write(store:BundleSnapshots.shared.root,version:key.version,generation:key.generation,
                                    to:output,compression:key.compression,progress:progress,isCancelled:cancelled)
    }
    private let lease: WorkspaceUseLease, lock=NSLock()
    let workspace: URL
    let id: UUID, legacy: URL
    private let signed: Bool, level: Int
    private var ticket: SharedSnapshotIPA.Ticket?, package: URL?
    private var closed=false, ownsLegacy=false
    init(id: UUID, legacy: URL, signed: Bool = false) {
        self.id=id; self.legacy=legacy; self.signed=signed
        let levels=[0,1,-1,9,-2],chosen=Self.getCompressionLevel()
        level=levels.indices.contains(chosen) ? levels[chosen] : -2
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("FeatherInstall_"+UUID().uuidString,isDirectory:true)
        workspace=directory;lease=WorkspaceUseLease(directory.lastPathComponent)
    }
    private func state<T>(_ f:() throws -> T) rethrows -> T {
        lock.lock(); defer {lock.unlock()}; return try f()
    }
    /// Reserve BEFORE the job scheduler admits I/O. A queued second reader
    /// can keep an existing result alive without starting an unadmitted writer.
    func reserveSnapshot(isCancelled:@escaping FeatherArchiveIO.CancellationCheck) async throws {
        try Task.checkCancellation()
        if isCancelled() { throw CancellationError() }
        if try state({ if closed { throw CancellationError() }; return ticket != nil }) { return }
        guard LibraryPayload.publishedSnapshot(id) else { return }
        let seal=try await SnapshotIPA.generation(store:BundleSnapshots.shared.root,version:id,cancelled:isCancelled)
        let key=SnapshotIPAKey(version:id,generation:seal,compression:level,signedRow:signed)
        try state {
            if closed || isCancelled() { throw CancellationError() }
            if ticket==nil { ticket=Self.shared.reserve(key) }
        }
    }
    func archive(progress:@escaping FeatherArchiveIO.ProgressUpdate,isCancelled:@escaping FeatherArchiveIO.CancellationCheck,
                 requireInstallCandidate:Bool=false) async throws -> URL {
        try await reserveSnapshot(isCancelled:isCancelled)
        let result: URL
        if let t=state({ticket}) {
            if requireInstallCandidate && !ImportInspection.regularFile(LibraryPayload.projection(id).appendingPathComponent(ImportInspection.markerName)) {
                throw NSError(domain:"Feather.InstallEligibility",code:1)
            }
            result=try await t.package(progress:progress,cancelled:isCancelled)
        } else {
            // No public source paths are archived directly. Preserve the legacy
            // lease, pinned-path validation and independent private stage.
            try state {
                if closed { throw CancellationError() }
                try FileManager.default.createDirectory(at:workspace,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                ownsLegacy=true
            }
            let appURL=try await LibraryPayload.stage(id:id,legacy:legacy,into:workspace,forSigning:false,cancelled:isCancelled,progress:progress)
            defer {try? FileManager.default.removeItem(at:appURL)}
            if requireInstallCandidate && !ImportInspection.candidate(appURL) { throw NSError(domain:"Feather.InstallEligibility",code:1) }
            result=workspace.appendingPathComponent("Package.ipa")
            try await FeatherArchiveIO.writeIPA(app:appURL,to:result,compression:level,progress:progress,isCancelled:isCancelled)
        }
        try state { if closed { throw CancellationError() }; package=result }
        return result
    }
    func export(_ file:URL,name:String,isCancelled:@escaping FeatherArchiveIO.CancellationCheck = { false },
                progress:@escaping FeatherArchiveIO.ProgressUpdate = { _,_ in }) throws -> URL {
        let t=try state { () -> SharedSnapshotIPA.Ticket? in
            guard !closed, package == file else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(EINVAL)) }
            return ticket
        }
        // Only app-owned Documents/Archives, not arbitrary caller-provided URLs.
        // Names are cosmetic: suffix UUID and non-replacing atomic publication.
        let safe=name.unicodeScalars.prefix(64).map { scalar -> String in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-_".unicodeScalars.contains(scalar)) ? String(scalar) : "_"
        }.joined()
        let final=(safe.isEmpty ? "Feather" : safe)+"-"+UUID().uuidString+".ipa"
        let docs=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        if let t {
            return try t.export { try SharedSnapshotIPA.export(folder:$0,documents:docs,name:final,exclusive:$1,cancelled:isCancelled,progress:progress) }
        }
        return try SharedSnapshotIPA.export(folder:workspace,documents:docs,name:final,exclusive:true,cancelled:isCancelled,progress:progress)
    }
    func clean() {
        let (t,owned)=state { () -> (SharedSnapshotIPA.Ticket?,Bool) in
            closed=true;let t=ticket,old=ownsLegacy;ticket=nil;package=nil;ownsLegacy=false;return (t,old)
        }
        t?.release()
        if owned { try? FileManager.default.removeItem(at:workspace) }
        lease.release()
    }
    deinit { clean() }
    static func getCompressionLevel() -> Int { (UserDefaults.standard.object(forKey:"Feather.compressionLevel") as? NSNumber)?.intValue ?? 4 }
}
