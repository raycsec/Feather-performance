import Foundation
import Combine
import CoreData
import UIKit

@MainActor
final class SigningRoutes: ObservableObject {
    static let shared=SigningRoutes()
    @Published private(set) var records:[SigningRoute]=[]
    @Published private(set) var unavailable=false
    private var book=RouteBook(), live=Set<UUID>()
    private let journal=RouteJournal(directory:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("FeatherRoutes-v1",isDirectory:true))
    private init() { refresh() }
    func record(_ id:UUID?)->SigningRoute? { id.flatMap(book.route) }

    private func hasExact(_ kind:RouteResultKind,_ id:UUID)throws->Bool {
        let request=NSFetchRequest<NSFetchRequestResult>(entityName:kind == .imported ? "Imported" : "Signed")
        request.predicate=NSPredicate(format:"uuid == %@",id.uuidString);request.fetchLimit=2
        let count=try Storage.shared.context.count(for:request)
        guard count==0 || count==1 else {throw RouteProblem.unreadable}
        return count==1
    }
    /// Reopen after unlock without overwriting an unreadable file, or inferring a deletion from a closed store.
    func refresh() {
        do {
            guard UIApplication.shared.isProtectedDataAvailable, !Storage.shared.container.persistentStoreCoordinator.persistentStores.isEmpty else { throw RouteProblem.unreadable }
            var b=try journal.read()
            let previous=b.routes
            try b.reconcile(live:live,has:hasExact)
            if previous != b.routes { try journal.write(b) }
            book=b; records=b.routes; unavailable=false
        } catch { unavailable=true }
    }
    private func update<T>(_ op:(inout RouteBook)throws->T)throws->T {
        guard !unavailable else { throw RouteProblem.unreadable }
        var b=book
        let result=try op(&b)
        do { try journal.write(b) } catch { unavailable=true; throw error }
        book=b; records=b.routes; return result
    }

    // A scoped Files URL is only an in-process argument to the normal importer, never a persisted bookmark.
    func importFile(_ file:URL,resuming id:UUID?) throws -> UUID {
        refresh()
        let r=try update { try $0.beginImport(route:id) }
        guard let a=r.importAttempt else { throw RouteProblem.unexpected }
        live.insert(r.id)
        let transfer=Download(id:r.id.uuidString,jobID:a.jobID,url:file,onlyArchiving:true)
        transfer.inboxVersionID=a.publicationID
        FR.importForSigning(file,download:transfer,stored:{ generation in
            try? self.update { try $0.checkpointInput(r.id,job:a.jobID,generation:generation) }
        }) { result in
            Task { @MainActor in
                let version=(try? result.get()).flatMap(UUID.init(uuidString:))
                self.live.remove(r.id)
                try? self.update { try $0.imported(r.id,job:a.jobID,result:version) }
            }
        }
        return r.id
    }
    func fromLibrary(_ imported:UUID)throws->UUID {
        refresh()
        guard try hasExact(.imported,imported) else { throw RouteProblem.unexpected }
        return try update { try $0.fromLibrary(imported).id }
    }
    func userConfirmed(_ id:UUID,imported:UUID)throws->RouteAttempt {
        refresh()
        guard try hasExact(.imported,imported) else { throw RouteProblem.unexpected }
        let a=try update { try $0.confirmSigning(id,imported:imported) }
        live.insert(id); return a
    }
    func preparedOutput(_ id: UUID, attempt:RouteAttempt, generation:RouteGeneration) {
        // A journal write failure cannot grant publication rights or delete a valid result.
        // The exact publication UUID was already reserved before the explicit attempt.
        try? update { try $0.checkpointOutput(id,job:attempt.jobID,generation:generation) }
    }
    func returned(_ id:UUID,attempt a:RouteAttempt,result:Result<String,Error>) {
        live.remove(id)
        let version=(try? result.get()).flatMap(UUID.init(uuidString:))
        try? update { try $0.signed(id,job:a.jobID,result:version) }
    }
    func existing(_ id:UUID,imported:UUID)throws {
        try update { try $0.keepExisting(id,imported:imported) }
    }
    func forget(_ id:UUID)throws { try update { try $0.forget(id) } }
}
