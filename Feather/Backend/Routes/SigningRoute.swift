// A route describes facts and links child jobs. It contains no executable signing request.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum RoutePhase: String, Codable, Sendable {
    case needsFile, importing, chooseIdentity, signing, reviewAndConfirm, signed, keptExisting
    var complete: Bool { self == .signed || self == .keptExisting }
}
enum RouteNote: String, Codable, Sendable { case reselectFile, importFailed, signingInterrupted, signingFailed, libraryItemMissing, signedItemMissing, unconfirmedSnapshot }
/// Immutable local storage identity, not a signature, credential or permission to run a job.
struct RouteGeneration: Codable, Equatable, Sendable {
    let version: UUID
    let manifest: String
    var valid: Bool {
        manifest.utf8.count == 64 && manifest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    func matches(version: UUID, manifest: String) -> Bool { valid && self.version == version && self.manifest == manifest }
}
struct RouteAttempt: Codable, Equatable, Sendable {
    let jobID: UUID
    let publicationID: UUID
    init(jobID:UUID=UUID(),publicationID:UUID=UUID()) { self.jobID=jobID; self.publicationID=publicationID }
}
struct PriorRouteChild:Codable,Equatable,Sendable {
    enum Kind:String,Codable,Sendable {case imported,signed}
    let jobID:UUID
    let kind:Kind
}
struct SigningRoute: Codable, Identifiable, Equatable, Sendable {
    let id:UUID
    let created:Date
    var updated:Date
    var phase:RoutePhase
    var note:RouteNote?
    var importAttempt:RouteAttempt?
    var signAttempt:RouteAttempt?
    var importedID:UUID?
    var signedID:UUID?
    var storedInput:RouteGeneration?
    var preparedOutput:RouteGeneration?
    var priorChildren:[PriorRouteChild]?
    mutating func archive(_ job:UUID?,as kind:PriorRouteChild.Kind) {
        guard let job else{return}
        priorChildren=Array(((priorChildren ?? [])+[PriorRouteChild(jobID:job,kind:kind)]).suffix(8))
    }
}
enum RouteProblem:Error { case unexpected, limit, unreadable }
enum RouteResultKind { case imported, signed }

struct RouteBook: Codable {
    private(set) var version=1
    private(set) var routes:[SigningRoute]=[]
    static let limit=24
    func route(_ id:UUID)->SigningRoute? { routes.first { $0.id==id } }
    mutating func beginImport(route id:UUID?, now:Date=Date()) throws -> SigningRoute {
        let new=RouteAttempt()
        if let id { return try change(id,[.needsFile],now:now) {
            $0.archive($0.importAttempt?.jobID,as:.imported)
            $0.archive($0.signAttempt?.jobID,as:.signed)
            $0.storedInput=nil; $0.preparedOutput=nil
            $0.phase = .importing; $0.note=nil; $0.importAttempt=new; $0.signAttempt=nil
        } }
        if routes.count>=Self.limit, let done=routes.lastIndex(where:{$0.phase.complete}) { routes.remove(at:done) }
        guard routes.count<Self.limit else { throw RouteProblem.limit }
        let route=SigningRoute(id:UUID(),created:now,updated:now,phase:.importing,importAttempt:new)
        routes.insert(route,at:0); return route
    }
    mutating func fromLibrary(_ imported:UUID,now:Date=Date()) throws -> SigningRoute {
        if let existing=routes.first(where:{$0.importedID==imported && !$0.phase.complete}) {
            guard [.chooseIdentity,.reviewAndConfirm].contains(existing.phase) else {throw RouteProblem.unexpected}
            return existing
        }
        if routes.count>=Self.limit,let done=routes.lastIndex(where:{$0.phase.complete}) {routes.remove(at:done)}
        guard routes.count<Self.limit else {throw RouteProblem.limit}
        let r=SigningRoute(id:UUID(),created:now,updated:now,phase:.chooseIdentity,importedID:imported)
        routes.insert(r,at:0);return r
    }
    /// Especially important on a verified dedup hit: this ID need not equal the reserved
    /// new publication ID. Persist the positive link before the final worker/UI callback.
    mutating func checkpointInput(_ id:UUID, job:UUID, generation:RouteGeneration) throws {
        _=try change(id,[.importing]) { r in
            guard r.importAttempt?.jobID==job, generation.valid, r.storedInput?.matches(version:generation.version,manifest:generation.manifest) != false else { throw RouteProblem.unexpected }
            r.storedInput=generation
        }
    }
    /// A sealed snapshot alone is NOT a signed-library commit. Never publish it on recovery;
    /// pre-publication still requires the live identity checks in the normal signing path.
    mutating func checkpointOutput(_ id:UUID, job:UUID, generation:RouteGeneration) throws {
        _=try change(id,[.signing]) { r in
            guard r.signAttempt?.jobID==job, r.signAttempt?.publicationID==generation.version,
                  generation.valid, r.preparedOutput == nil || r.preparedOutput == generation else { throw RouteProblem.unexpected }
            r.preparedOutput=generation
        }
    }
    // A nil result is a factual worker failure, never permission to sign anyway.
    mutating func imported(_ id:UUID, job:UUID, result:UUID?) throws {
        _=try change(id,[.importing]) { r in
            guard r.importAttempt?.jobID==job, r.storedInput == nil || r.storedInput?.version == result else { throw RouteProblem.unexpected }
            r.importedID=result; r.phase=result==nil ? .needsFile : .chooseIdentity
            r.note=result==nil ? .importFailed : nil
        }
    }
    /// Only the explicit Start Signing control invokes this method; recovery cannot do so.
    mutating func confirmSigning(_ id:UUID, imported:UUID) throws -> RouteAttempt {
        let a=RouteAttempt()
        _=try change(id,[.chooseIdentity,.reviewAndConfirm]) { r in
            guard r.importedID==imported else { throw RouteProblem.unexpected }
            r.archive(r.signAttempt?.jobID,as:.signed)
            r.preparedOutput=nil; r.phase = .signing; r.signAttempt=a; r.note=nil
        }
        return a
    }
    mutating func signed(_ id:UUID, job:UUID, result:UUID?) throws {
        _=try change(id,[.signing]) { r in
            guard let a=r.signAttempt,a.jobID==job, result==nil || a.publicationID==result else { throw RouteProblem.unexpected }
            r.phase = result==nil ? .reviewAndConfirm : .signed; r.signedID=result
            r.note = result==nil ? (r.preparedOutput == nil ? .signingFailed : .unconfirmedSnapshot) : nil
        }
    }
    mutating func keepExisting(_ id:UUID, imported:UUID) throws {
        _=try change(id,[.chooseIdentity,.reviewAndConfirm]) { r in
            guard r.importedID==imported else { throw RouteProblem.unexpected }
            r.phase = .keptExisting; r.note=nil
        }
    }
    mutating func forget(_ id:UUID) throws {
        guard let i=routes.firstIndex(where:{$0.id==id}),![RoutePhase.importing,.signing].contains(routes[i].phase) else { throw RouteProblem.unexpected }
        routes.remove(at:i) // The route never owns, deletes or changes either library result.
    }
    /// Reconcile only through exact positive local DB identities. Unavailable DB = throw, not absent.
    /// This reducer does NO worker dispatch. Re-selecting an external input or re-signing requires UI.
    mutating func reconcile(live:Set<UUID>,has:(RouteResultKind,UUID)throws->Bool,now:Date=Date()) throws {
        for i in routes.indices {
            var r=routes[i]; guard !live.contains(r.id) else { continue }
            switch r.phase {
            case .importing:
                guard let a=r.importAttempt else { throw RouteProblem.unreadable }
                let actual = r.storedInput?.version ?? a.publicationID
                if try has(.imported,actual) {
                    r.importedID=actual; r.phase = .chooseIdentity; r.note=nil
                } else { r.phase = .needsFile; r.note = .reselectFile; r.storedInput=nil }
            case .signing:
                guard let a=r.signAttempt else { throw RouteProblem.unreadable }
                if try has(.signed,a.publicationID) {
                    r.signedID=a.publicationID; r.phase = .signed; r.note=nil
                } else { r.phase = .reviewAndConfirm; r.note = r.preparedOutput == nil ? .signingInterrupted : .unconfirmedSnapshot }
            case .chooseIdentity,.reviewAndConfirm:
                guard let input=r.importedID else { throw RouteProblem.unreadable }
                // A post-commit interruption or a late worker error must not suggest signing
                // again if the exact prior output was in fact committed. Never pick a sibling.
                if r.phase == .reviewAndConfirm, let out=r.signAttempt?.publicationID, try has(.signed,out) {
                    r.phase = .signed; r.signedID=out; r.note=nil
                } else if try !has(.imported,input) {
                    r.phase = .needsFile; r.note = .libraryItemMissing; r.importedID=nil; r.storedInput=nil
                }
            case .signed:
                guard let id=r.signedID else {throw RouteProblem.unreadable}
                r.note = try has(.signed,id) ? nil : .signedItemMissing
            default: continue
            }
            if r != routes[i] { r.updated=now; routes[i]=r }
        }
    }
    var valid:Bool {
        guard version==1,routes.count<=Self.limit,Set(routes.map(\.id)).count==routes.count else {return false}
        let attempts=routes.flatMap { [$0.importAttempt?.jobID,$0.signAttempt?.jobID].compactMap { $0 } }
        let prior=routes.flatMap { ($0.priorChildren ?? []).map(\.jobID) }
        guard routes.allSatisfy({($0.priorChildren?.count ?? 0)<=8}),Set(attempts+prior).count==attempts.count+prior.count else {return false}
        return routes.allSatisfy { r in
            if r.phase != .signed && r.signedID != nil { return false }
            if let g=r.storedInput, !g.valid || (r.phase != .importing && r.importedID != g.version) { return false }
            if let g=r.preparedOutput, !g.valid || r.signAttempt?.publicationID != g.version { return false }
            switch r.phase {
            case .needsFile: return r.importedID==nil
            case .importing: return r.importAttempt != nil && r.importedID==nil
            case .chooseIdentity,.keptExisting: return r.importedID != nil
            case .signing,.reviewAndConfirm: return r.importedID != nil && r.signAttempt != nil
            case .signed: return r.importedID != nil && r.signedID != nil && r.signAttempt?.publicationID==r.signedID
            }
        }
    }
    private mutating func change(_ id:UUID,_ allowed:[RoutePhase],now:Date=Date(),_ body:(inout SigningRoute)throws->Void)throws->SigningRoute {
        guard let i=routes.firstIndex(where:{$0.id==id}), allowed.contains(routes[i].phase) else { throw RouteProblem.unexpected }
        var record=routes[i]; try body(&record); record.updated=now; routes[i]=record; return record
    }
}

struct RouteJournal {
    let directory:URL
    private let fm=FileManager.default
    private var file:URL { directory.appendingPathComponent("routes-v1.json") }
    private func info(_ u:URL)throws->stat? {
        var s=stat()
        if lstat(u.path,&s) != 0 { if errno==ENOENT {return nil}; throw RouteProblem.unreadable }; return s
    }
    private func ensureDirectory()throws {
        let parent=directory.deletingLastPathComponent()
        try fm.createDirectory(at:parent,withIntermediateDirectories:true)
        guard let ps=try info(parent), ps.st_mode & mode_t(S_IFMT)==mode_t(S_IFDIR) else { throw RouteProblem.unreadable }
        if mkdir(directory.path,0o700) != 0 && errno != EEXIST { throw RouteProblem.unreadable }
        guard let s=try info(directory),s.st_mode & mode_t(S_IFMT)==mode_t(S_IFDIR) else { throw RouteProblem.unreadable }
        #if os(iOS)
        var dir=directory,values=URLResourceValues(); values.isExcludedFromBackup=true; try dir.setResourceValues(values)
        #if !targetEnvironment(macCatalyst)
        try fm.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:dir.path)
        #endif
        #endif
    }
    func read()throws->RouteBook {
        try ensureDirectory()
        guard let s=try info(file) else { return RouteBook() }
        guard s.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),s.st_nlink==1,s.st_size<65536 else { throw RouteProblem.unreadable }
        let fd=open(file.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else { throw RouteProblem.unreadable }
        let h=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        guard let data=try h.read(upToCount:65536),data.count==s.st_size else {throw RouteProblem.unreadable}
        let book=try JSONDecoder().decode(RouteBook.self,from:data)
        guard book.valid else { throw RouteProblem.unreadable }
        return book
    }
    func write(_ book:RouteBook)throws {
        try ensureDirectory()
        let data=try JSONEncoder().encode(book)
        guard data.count<65536 else { throw RouteProblem.limit }
        let tmp=directory.appendingPathComponent("checkpoint")
        // Single app-process/MainActor writer. Remove only this known interrupted temporary regular file.
        if let s=try info(tmp) {
            guard s.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG), s.st_nlink==1 else { throw RouteProblem.unreadable }
            try fm.removeItem(at:tmp)
        }
        let fd=open(tmp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else {throw RouteProblem.unreadable}
        let h=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? fm.removeItem(at:tmp)}
        #if os(iOS) && !targetEnvironment(macCatalyst)
        try fm.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:tmp.path)
        #endif
        try h.write(contentsOf:data);try h.synchronize();try h.close()
        guard rename(tmp.path,file.path)==0 else {throw RouteProblem.unreadable}
        for u in [directory,directory.deletingLastPathComponent()] {
            let dirFD=open(u.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);guard dirFD>=0 else {throw RouteProblem.unreadable}
            let ok=fsync(dirFD)==0;_ = close(dirFD);guard ok else {throw RouteProblem.unreadable}
        }
    }
}
