// Explicit, resumable adoption of a committed Core Data row. The old Files tree is
// always retained. An interrupted migration does NOT switch signing/display away
// from it, nor invoke the new-import pending/abort transaction.
import Foundation
import CoreData

struct LegacyVersionChoice: Identifiable, Sendable {
    let id:UUID, signed:Bool, title:String, identifier:String
}
@MainActor enum LegacyMigration {
    static func records() throws -> [LegacyVersionChoice] {
        let storage=Storage.shared
        guard !storage.container.persistentStoreCoordinator.persistentStores.isEmpty else {throw LegacyIssue.unavailable}
        var list=[LegacyVersionChoice]()
        for signed in [false,true] {
            let r=NSFetchRequest<NSDictionary>(entityName:signed ? "Signed":"Imported")
            r.resultType = .dictionaryResultType;r.propertiesToFetch=["uuid","name","identifier"]
            r.fetchBatchSize=128; r.sortDescriptors=[NSSortDescriptor(key:"date",ascending:false)]
            for row in try storage.context.fetch(r) {
                guard let s=row["uuid"] as? String,let id=UUID(uuidString:s),s==id.uuidString,
                      let bid=row["identifier"] as? String,!bid.isEmpty else {continue}
                list.append(.init(id:id,signed:signed,title:row["name"] as? String ?? bid,identifier:bid))
            }
        }
        return list
    }
    static func choices() async throws -> [LegacyVersionChoice] {
        let rows=try records()
        return try await Task.detached(priority:.utility) {
            var seen=Set<UUID>(), repeated=Set<UUID>()
            for row in rows where !seen.insert(row.id).inserted {repeated.insert(row.id)}
            return try rows.filter {row in
                try Task.checkCancellation()
                guard !repeated.contains(row.id) else {return false}
                let legacy=LibraryPayload.legacyRoot(id:row.id,signed:row.signed)
                return (try? LibraryWriteMarker.exists(LibraryPayload.directory("migration",row.id))) == true || (try? LibraryPayload.legacySource(id:row.id,legacy:legacy,strict:false)) != nil
            }
        }.value
    }
    private static func checkRow(_ row:LegacyVersionChoice) throws {
        // Fetch just this UUID under both entities; not a truthy fileExists or a display cache.
        let storage=Storage.shared
        guard !storage.container.persistentStoreCoordinator.persistentStores.isEmpty else {throw LegacyIssue.unavailable}
        for signed in [false,true] {
            let r=NSFetchRequest<NSDictionary>(entityName:signed ? "Signed":"Imported")
            r.resultType = .dictionaryResultType;r.propertiesToFetch=["identifier"]
            r.predicate=NSPredicate(format:"uuid == %@",row.id.uuidString);r.fetchLimit=2
            let rows=try storage.context.fetch(r)
            if signed==row.signed {
                guard rows.count==1,rows[0]["identifier"] as? String==row.identifier else {throw LegacyIssue.inconsistent}
            } else if !rows.isEmpty {throw LegacyIssue.inconsistent}
        }
    }
    static func preview(_ row:LegacyVersionChoice) async throws -> (UInt64?,UInt64?,Bool) {
        try checkRow(row)
        let complete = LibraryPayload.publishedSnapshot(row.id) && LibraryPayload.hasProjection(row.id)
        do {
            let result=try await Task.detached(priority:.utility) {
                try LibraryPayload.legacySource(id:row.id,legacy:LibraryPayload.legacyRoot(id:row.id,signed:row.signed)).estimate()
            }.value
            return (result.logical,result.allocated,complete)
        } catch {
            if (try? LibraryWriteMarker.exists(LibraryPayload.directory("migration",row.id)))==true,
               (try? BundleSnapshots.shared.versionExistsForWrite(row.id))==true {return(nil,nil,false)}
            throw error
        }
    }
    static func migrate(_ row:LegacyVersionChoice, progress:@escaping LegacySnapshotIO.Progress) async throws {
        guard !JobCenter.shared.jobs.contains(where:{$0.status == .running}) else {throw LegacyIssue.busy}
        let store=BundleSnapshots.shared,id=row.id
        try await LegacyAdoption.perform(id:id,signed:row.signed,identifier:row.identifier,
            documents:LibraryPayload.documentsAnchor(),views:LibraryPayload.base,store:store.root,
            policy:BundleSnapshotEncodingPolicy.effectiveValue,
            checkRow:{try checkRow(row)}, versionExists:{try store.versionExistsForWrite(id)},
            readInfo:{try await store.read(version:id,path:"Info.plist",maxBytes:4<<20)},
            publish:{result in _=try await LibraryPayload.publishSnapshotProjection(id:id,appName:result.name,generation:result.seal,cancelled:{Task.isCancelled})},
            progress:progress)
    }
}
