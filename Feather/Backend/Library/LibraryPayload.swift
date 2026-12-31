import Foundation
import CoreData

/// New rows store one private immutable snapshot and a bounded UI projection.
/// A projection is NEVER used as an installation/signing/export input.
enum LibraryPayload {
    enum Problem: LocalizedError {
        case unavailable, invalid, collision
        var errorDescription: String? { NSLocalizedString("Library version unavailable or inconsistent. Reimport the original package.", comment: "") }
    }
    static var base: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FeatherLibraryViews-v1", isDirectory:true) }
    static func directory(_ group: String, _ id: UUID) -> URL { base.appendingPathComponent(group).appendingPathComponent(id.uuidString) }
    static func projection(_ id: UUID) -> URL { directory("views",id) }
    static func hasProjection(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: projection(id).path) }
    static func legacyRoot(id: UUID, signed: Bool) -> URL { signed ? FileManager.default.signed(id.uuidString) : FileManager.default.unsigned(id.uuidString) }
    static func displayDirectory(id: UUID, legacy: URL) -> URL {
        // Protected/unreadable authority is not permission to route to Files.
        guard let pending=try? LibraryWriteMarker.exists(directory("migration",id)) else {return projection(id)}
        if pending {return legacy}
        guard let view=try? LibraryWriteMarker.exists(projection(id)) else {return projection(id)}
        if view {return projection(id)}
        return (try? BundleSnapshots.shared.versionExistsForWrite(id)) == false ? legacy : projection(id)
    }

    static func writeMarker(_ group: String, id: UUID) throws {
        let marker = directory(group,id), fm=FileManager.default
        try fm.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories:true)
        if !fm.fileExists(atPath: marker.path) { try Data([1]).write(to: marker, options:.withoutOverwriting) }
    }
    /// Authorize only a new, app-owned UUID. An existing pending marker belongs to another
    /// attempt or recovery: never overwrite it, use its data, or delete its version.
    static func reserveCapture(_ id: UUID) throws {
        let reservation = try LegacyVersionLease.acquire([id]); defer { reservation.release() }
        guard !migrationPending(id) else { throw Problem.collision }
        let marker = directory("pending", id)
        try LibraryWriteMarker.reserve(marker)
        do {
            guard !(try LibraryWriteMarker.exists(directory("unconfirmed", id))), !(try LibraryWriteMarker.exists(projection(id))),
                  !(try BundleSnapshots.shared.versionExistsForWrite(id))
            else { throw Problem.collision }
        } catch {
            try? FileManager.default.removeItem(at: marker)
            throw error
        }
    }
    /// On a negative/uncertain native result, do not remove a version that the
    /// caller never received ownership of. A separate quarantine marker is never
    /// interpreted by launch-time cleanup as permission to erase an existing version.
    static func preserveUnownedFailure(_ id: UUID, error: Error) {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(EEXIST) {
            published(id)
            return
        }
        if (try? BundleSnapshots.shared.versionExistsForWrite(id)) == false {
            published(id)
            return
        }
        let source = directory("pending", id), uncertain = directory("unconfirmed", id)
        do {
            try FileManager.default.createDirectory(at: uncertain.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: source, to: uncertain)
        } catch { /* Keep original evidence. Never erase a version to repair a bookkeeping error. */ }
    }
    static func published(_ id: UUID) { try? FileManager.default.removeItem(at: directory("pending",id)) }
    static func abort(_ id: UUID) async throws {
        let fm=FileManager.default
        if try BundleSnapshots.shared.versionExistsForWrite(id) { try await BundleSnapshots.shared.removeVersion(id) }
        if try LibraryWriteMarker.exists(projection(id)) { try fm.removeItem(at: projection(id)) }
        published(id); try? fm.removeItem(at: directory("deleting",id))
    }

    static func capture(_ source: URL, id: UUID, signatureHint: Bool, cancelled: @escaping @Sendable ()->Bool,
                        progress: @escaping @Sendable (Int64,Int64)->Void) async throws -> String {
        try reserveCapture(id)
        var owned = false
        do {
            let stats = try await BundleSnapshots.shared.capture(app:source,version:id,cancelled:cancelled,progress:progress)
            owned = true
            if cancelled() { throw CancellationError() }
            try publishProjection(source, id:id, signatureHint:signatureHint)
            return stats.manifestSHA256
        } catch {
            if owned { try? await abort(id) } else { preserveUnownedFailure(id, error: error) }
            throw error
        }
    }
    private static func publishProjection(_ source: URL, id: UUID, signatureHint: Bool) throws {
        let fm=FileManager.default, target=projection(id), parent=target.deletingLastPathComponent()
        try fm.createDirectory(at:parent,withIntermediateDirectories:true)
        let draft=parent.appendingPathComponent(".metadata-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:draft,withIntermediateDirectories:false); defer { try? fm.removeItem(at:draft) }
        let display=draft.appendingPathComponent(source.lastPathComponent,isDirectory:true)
        try fm.createDirectory(at:display,withIntermediateDirectories:false)
        let info=source.appendingPathComponent("Info.plist")
        guard let v=try? info.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              v.isRegularFile==true, v.isSymbolicLink==false, let n=v.fileSize,n>0,n<=4*1024*1024 else { throw Problem.invalid }
        try fm.copyItem(at:info,to:display.appendingPathComponent("Info.plist"))
        // Do not cache the executable, complete Assets.car or a second application tree.
        if let stem=Bundle(url:source)?.iconFileName, !stem.isEmpty, !stem.contains("/"), !stem.contains("\\") {
            var remaining=2*1024*1024
            for name in Set([stem,stem+".png",stem+"@2x.png",stem+"@3x.png",stem+"@2x~ipad.png",stem+"~ipad.png"]).sorted() where name.lowercased().hasSuffix(".png") {
                let u=source.appendingPathComponent(name)
                guard let v=try? u.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),v.isRegularFile==true,v.isSymbolicLink==false,let n=v.fileSize,n>0,n<=remaining else { continue }
                try fm.copyItem(at:u,to:display.appendingPathComponent(name));remaining-=n
            }
        }
        if signatureHint { try Data([1]).write(to:draft.appendingPathComponent(ImportInspection.markerName)) }
        try fm.moveItem(at:draft,to:target)
    }
    static func stage(id: UUID, legacy: URL, into dest: URL, forSigning: Bool = true, expected: RouteGeneration? = nil, cancelled: @escaping @Sendable ()->Bool,
                      progress: @escaping @Sendable (Int64,Int64)->Void) async throws -> URL {
        let result: URL
        let migrating=try LibraryWriteMarker.exists(directory("migration",id))
        let snap=try BundleSnapshots.shared.versionExistsForWrite(id)
        if let expected, !expected.valid || expected.version != id { throw JobIssue(reason:.sourceChanged) }
        if !migrating && snap {
            result = try await BundleSnapshots.shared.materialize(version:id,into:dest,expectedManifest:expected?.manifest,cancelled:cancelled,progress:progress)
        } else {
            guard expected == nil else { throw JobIssue(reason:.sourceChanged) } // No legacy fallback for a sealed route.
            let reading=try LegacyVersionLease.acquire([id]); defer {reading.release()}
            guard !cancelled() else {throw CancellationError()}
            if !migrating, try LibraryWriteMarker.exists(projection(id)) {throw Problem.unavailable}
            let source = try legacySource(id:id,legacy:legacy)
            result = try await LegacySnapshotIO.stage(source,into:dest,cancelled:cancelled,progress:progress)
        }
        if forSigning {
            do {try await LegacySigningAdmission.check(result,cancelled:cancelled)}
            catch {try? FileManager.default.removeItem(at:result);throw error}
        }
        return result
    }
    @MainActor static func exists(_ name:String, _ id:UUID, storage:Storage) throws -> Bool {
        let request=NSFetchRequest<NSFetchRequestResult>(entityName:name)
        request.predicate=NSPredicate(format:"uuid == %@",id.uuidString);request.fetchLimit=1
        return try storage.context.count(for:request)>0
    }
    /// Fresh SQLite view only: a stale UI row or pending local edit cannot attest to publication.
    @MainActor static func committedImportIdentifier(_ id: UUID, storage: Storage) async throws -> String? {
        guard LibraryAccess.shared.ready,storage.container.persistentStoreCoordinator.persistentStores.count==1 else { throw Problem.unavailable }
        let reader=storage.container.newBackgroundContext()
        return try await reader.perform {
            let request=NSFetchRequest<NSDictionary>(entityName:"Imported")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["identifier"]
            request.includesPendingChanges=false
            request.predicate=NSPredicate(format:"uuid == %@",id.uuidString);request.fetchLimit=2
            let matches=try reader.fetch(request)
            if matches.isEmpty { return nil }
            guard matches.count==1,let bid=matches[0]["identifier"] as? String,!bid.isEmpty else { throw Problem.invalid }
            return bid
        }
    }
    /// Only explicit write-ahead markers, only a positively accessible DB. Never
    /// infer deletions from a protected/unavailable database or arbitrary paths.
    @MainActor static func recover(_ storage:Storage) {
        guard !storage.container.persistentStoreCoordinator.persistentStores.isEmpty else { return }
        let fm=FileManager.default
        for group in ["pending","deleting"] {
            for marker in (try? fm.contentsOfDirectory(at:base.appendingPathComponent(group),includingPropertiesForKeys:nil)) ?? [] {
                guard let id=UUID(uuidString:marker.lastPathComponent),id.uuidString==marker.lastPathComponent else { continue }
                do {
                    let live = try exists("Imported",id,storage:storage) || exists("Signed",id,storage:storage)
                    if live { try? fm.removeItem(at:marker) } else { Task.detached(priority:.utility) { try? await abort(id) } }
                } catch { continue }
            }
        }
    }
}
