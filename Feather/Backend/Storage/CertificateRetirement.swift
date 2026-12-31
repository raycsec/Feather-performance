// A cleanup receipt and the row deletion commit to the same persistent store.
// No credential bytes, paths, or passwords are retained in a receipt.
import CoreData
import Foundation

enum CertificateRetirement {
    enum Selection { case one(NSManagedObjectID), all }
    enum Failure: Error { case invalidIdentity, staleSelection, unavailable, cleanupPending, identityInUse }
    static let receiptEntity = "PendingCertificateCleanup"
    private static let queue = DispatchQueue(label: "Feather.certificate-retirement", qos: .utility)
    private static let lock = NSRecursiveLock()

    static func synchronized<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try operation()
    }

    // UI-side imports/migration never wait on expensive file/Keychain cleanup.
    static func whileIdle<T>(_ operation: () throws -> T) throws -> T {
        guard lock.try() else { throw Failure.identityInUse }
        defer { lock.unlock() }
        return try operation()
    }

    private static func fresh<T>(_ container: NSPersistentContainer,
                                 _ block: (NSManagedObjectContext) throws -> T) throws -> T {
        guard container.persistentStoreCoordinator.persistentStores.count == 1 else { throw Failure.unavailable }
        let context = container.newBackgroundContext()
        context.mergePolicy = NSErrorMergePolicy
        return try context.performAndWait { try block(context) }
    }

    static func valid(_ id: String) -> Bool {
        UUID(uuidString: id)?.uuidString.lowercased() == id.lowercased()
    }

    private static func request(_ entity: String, key: String, id: String) -> NSFetchRequest<NSManagedObject> {
        let query = NSFetchRequest<NSManagedObject>(entityName: entity)
        query.predicate = NSPredicate(format: "%K ==[c] %@", key, id)
        return query
    }

    static func checkNewIdentity(_ id: String, in container: NSPersistentContainer) throws {
        guard valid(id) else { throw Failure.invalidIdentity }
        try fresh(container) { context in
            guard try context.count(for: request("CertificatePair", key: "uuid", id: id)) == 0,
                  try context.count(for: request(receiptEntity, key: "materialID", id: id)) == 0
            else { throw Failure.identityInUse }
        }
    }

    private static func live(_ objectID: NSManagedObjectID, id: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        guard valid(id), !objectID.isTemporaryID,
              objectID.persistentStore === context.persistentStoreCoordinator?.persistentStores.first,
              let row = try? context.existingObject(with: objectID), row.entity.name == "CertificatePair",
              row.value(forKey: "uuid") as? String == id else { throw Failure.staleSelection }
        return row
    }

    static func checkLiveRow(_ objectID: NSManagedObjectID, id: String, in container: NSPersistentContainer) throws {
        try fresh(container) { context in _ = try live(objectID, id: id, in: context) }
    }

    // A background certificate edit can commit before its UI context has merged.
    // The signing checkpoints must read this row, not the old view object.
    static func checkSigningRow(_ objectID: NSManagedObjectID, id: String,
                                in container: NSPersistentContainer, now: Date = Date(), requireNoLegacyPassword: Bool = false) throws {
        try fresh(container) { context in
            let current = try live(objectID, id: id, in: context)
            if requireNoLegacyPassword {
                // A case-insensitive UUID directory may have old aliases. Repair
                // one uniquely owned missing credential only, not shared/pending
                // material (ordinary signing continues to use its existing rules).
                guard current.value(forKey:"password")==nil,
                      try context.count(for:request("CertificatePair",key:"uuid",id:id))==1,
                      try context.count(for:request(receiptEntity,key:"materialID",id:id))==0
                else {throw Failure.staleSelection}
            }
            guard (current.value(forKey: "revoked") as? NSNumber)?.boolValue != true,
                  let expires = current.value(forKey: "expiration") as? Date, expires > now
            else { throw Failure.staleSelection }
        }
    }

    enum Edit { case nickname(String?), revoked }
    static func update(_ edit: Edit, objectID: NSManagedObjectID, id: String, in container: NSPersistentContainer) throws {
        try synchronized {
            try fresh(container) { context in
                let row = try live(objectID, id: id, in: context)
                switch edit {
                case .nickname(let name): row.setValue(name, forKey: "nickname")
                case .revoked: row.setValue(true, forKey: "revoked")
                }
                if context.hasChanges { try context.save() }
            }
        }
    }

    static func scheduleUpdate(_ edit: Edit, objectID: NSManagedObjectID, id: String, in container: NSPersistentContainer,
                               completed: @escaping (Error?) -> Void) {
        queue.async {
            do { try update(edit, objectID: objectID, id: id, in: container); DispatchQueue.main.async { completed(nil) } }
            catch { DispatchQueue.main.async { completed(error) } }
        }
    }

    // One commit for the user's selection, including a batch. Nullify relationships
    // normally rather than issuing an NSBatchDelete with stale in-memory objects.
    static func commit(_ selection: Selection, in container: NSPersistentContainer,
                       cancelled: () -> Bool = { false }) throws {
        try synchronized {
            try fresh(container) { context in
                let rows: [NSManagedObject]
                switch selection {
                case .all:
                    let q = NSFetchRequest<NSManagedObject>(entityName: "CertificatePair")
                    q.fetchBatchSize = 64; rows = try context.fetch(q)
                case .one(let id):
                    guard !id.isTemporaryID, id.persistentStore === context.persistentStoreCoordinator?.persistentStores.first,
                          let row = try? context.existingObject(with: id), row.entity.name == "CertificatePair"
                    else { throw Failure.staleSelection }
                    rows = [row]
                }
                var materials = Set<String>()
                for row in rows {
                    guard !cancelled() else { throw CancellationError() }
                    guard let id = row.value(forKey: "uuid") as? String, valid(id) else { throw Failure.invalidIdentity }
                    materials.insert(id)
                    context.delete(row)
                }
                for id in materials {
                    let receipt = NSEntityDescription.insertNewObject(forEntityName: receiptEntity, into: context)
                    receipt.setValue(id, forKey: "materialID")
                }
                guard !cancelled() else { throw CancellationError() }
                if context.hasChanges { try context.save() }
            }
        }
    }

    static func drain(_ container: NSPersistentContainer, removeFiles: (String) throws -> Void,
                      removeSecret: (String) throws -> Void) throws {
        let ids = try fresh(container) { context -> Set<String> in
            guard context.persistentStoreCoordinator?.persistentStores.first?.isReadOnly == false else { throw Failure.unavailable }
            let q = NSFetchRequest<NSDictionary>(entityName: receiptEntity)
            q.resultType = .dictionaryResultType
            q.propertiesToFetch = ["materialID"]
            q.returnsDistinctResults = true
            return try Set(context.fetch(q).map {
                guard let id = $0["materialID"] as? String, valid(id) else { throw Failure.invalidIdentity }
                return id
            })
        }
        var incomplete = false
        for id in ids {
            do {
                try synchronized {
                    try fresh(container) { context in
                        // Exact spelling matters for Keychain, case-insensitive aliasing
                        // matters for the file system. Preserve all spellings while shared.
                        let q = NSFetchRequest<NSManagedObject>(entityName: receiptEntity)
                        q.predicate = NSPredicate(format: "materialID == %@", id)
                        let receipts = try context.fetch(q)
                        guard !receipts.isEmpty,
                              try context.count(for: request("CertificatePair", key: "uuid", id: id)) == 0
                        else { return }
                        try removeFiles(id)
                        try removeSecret(id)
                        for receipt in receipts { context.delete(receipt) }
                        try context.save()
                    }
                }
            } catch { incomplete = true }
        }
        if incomplete { throw Failure.cleanupPending }
    }

    static func schedule(_ selection: Selection?, in container: NSPersistentContainer,
                         removeFiles: @escaping (String) throws -> Void, removeSecret: @escaping (String) throws -> Void,
                         completion: @escaping (_ committed: Bool, _ error: Error?) -> Void) {
        queue.async {
            var committed = false
            do {
                if let selection { try commit(selection, in: container); committed = true }
                try drain(container, removeFiles: removeFiles, removeSecret: removeSecret)
                let didCommit = committed
                DispatchQueue.main.async { completion(didCommit, nil) }
            } catch {
                let didCommit = committed
                DispatchQueue.main.async { completion(didCommit, error) }
            }
        }
    }
}
