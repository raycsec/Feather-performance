import Foundation

extension LibraryPayload {
    static func documentsAnchor() -> URL {FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]}
    static func legacySource(id:UUID, legacy:URL, strict:Bool=true) throws -> LegacyLibraryAnchor {
        guard legacy.isFileURL else {throw LegacyIssue.unsafe}
        let parts=legacy.pathComponents, signed=parts==legacyRoot(id:id,signed:true).pathComponents
        guard signed || parts==legacyRoot(id:id,signed:false).pathComponents else {throw LegacyIssue.unsafe}
        return try LegacyLibraryAnchor(anchor:documentsAnchor(),components:[signed ? "Signed":"Unsigned",id.uuidString],strict:strict)
    }
    static func displayApp(id:UUID,signed:Bool) -> URL? {
        let old=legacyRoot(id:id,signed:signed)
        if displayDirectory(id:id,legacy:old)==old {
            return try? legacySource(id:id,legacy:old,strict:false).url
        }
        let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return try? LegacyLibraryAnchor(anchor:support,components:["FeatherLibraryViews-v1","views",id.uuidString],strict:false).url
    }
    // While an explicit migration is unfinished, keep the original authoritative.
    // A missing protected marker is NOT the same as a confirmed ENOENT.
    static func migrationPending(_ id:UUID) -> Bool {
        (try? LibraryWriteMarker.exists(directory("migration",id))) ?? true
    }
    static func publishedSnapshot(_ id:UUID) -> Bool {
        !migrationPending(id) && BundleSnapshots.shared.hasVersion(id)
    }
}
