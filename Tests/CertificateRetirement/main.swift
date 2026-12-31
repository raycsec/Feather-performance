// Apple-only integration gate. Real Core Data/SQLite and both exact app models,
// isolated random files and an in-memory dummy password store; no real Keychain.
import CoreData
import Foundation

@objc(CertificatePair) final class FixturePair: NSManagedObject {}
@objc(Signed) final class FixtureSigned: NSManagedObject {}
@objc(Imported) final class FixtureImported: NSManagedObject {}
@objc(AltSource) final class FixtureAltSource: NSManagedObject {}
@objc(AppSourceMetadata) final class FixtureMetadata: NSManagedObject {}

enum Fail: Error { case invariant(String), injected }
typealias Flow = CertificateRetirement
func require(_ ok: Bool, _ reason: String) throws { if !ok { throw Fail.invariant(reason) } }
func expectError(_ body: () throws -> Void) throws {
    var failed = false; do { try body() } catch { failed = true }
    try require(failed, "expected error")
}

let models = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let base = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let db = base.appendingPathComponent("test.sqlite")
let fm = FileManager.default
func open(_ name: String, _ readOnly: Bool = false) throws -> NSPersistentContainer {
    guard let model = NSManagedObjectModel(contentsOf: models.appendingPathComponent(name + ".mom")) else { throw Fail.invariant("model") }
    let c = NSPersistentContainer(name: "Feather", managedObjectModel: model)
    let d = NSPersistentStoreDescription(url: db)
    d.shouldAddStoreAsynchronously = false
    d.shouldMigrateStoreAutomatically = true
    d.shouldInferMappingModelAutomatically = true
    d.isReadOnly = readOnly
    c.persistentStoreDescriptions = [d]
    var failure: Error?
    c.loadPersistentStores { _, error in failure = error }
    if let failure { throw failure }
    return c
}
func close(_ c: NSPersistentContainer) throws {
    c.viewContext.reset()
    for store in c.persistentStoreCoordinator.persistentStores { try c.persistentStoreCoordinator.remove(store) }
}
func addPair(_ id: String, _ c: NSPersistentContainer, legacy: Bool = false) throws -> NSManagedObjectID {
    let row = NSEntityDescription.insertNewObject(forEntityName: "CertificatePair", into: c.viewContext)
    row.setValue(id, forKey: "uuid")
    row.setValue(false, forKey:"revoked"); row.setValue(false, forKey:"ppQCheck")
    row.setValue(Date(), forKey: "date"); row.setValue(Date(), forKey: "expiration")
    if legacy { row.setValue("fixture-only", forKey: "password") }
    try c.viewContext.save(); return row.objectID
}
func rows(_ entity: String, _ c: NSPersistentContainer) throws -> [NSManagedObject] {
    try c.viewContext.fetch(NSFetchRequest(entityName: entity))
}
func counts(_ c: NSPersistentContainer, _ pairs: Int, _ pending: Int) throws {
    c.viewContext.reset()
    try require(try rows("CertificatePair", c).count == pairs, "incorrect pair count")
    try require(try rows(Flow.receiptEntity, c).count == pending, "incorrect durable receipt count")
}

let id = "831D786A-AA37-467A-B8EB-09D901CD59ED", other = UUID().uuidString
let signedID = UUID().uuidString
do {
    let old = try open("Feather"); _ = try addPair(id, old, legacy: true)
    let signed = NSEntityDescription.insertNewObject(forEntityName:"Signed", into:old.viewContext)
    signed.setValue(signedID,forKey:"uuid"); signed.setValue(Date(),forKey:"date")
    for field in ["name","version","identifier"] { signed.setValue("test",forKey:field) }
    signed.setValue(try rows("CertificatePair",old).first!,forKey:"certificate")
    try old.viewContext.save(); try close(old)
}
var c = try open("FeatherRetirement")
try counts(c,1,0)
try require((try rows("CertificatePair",c)[0].value(forKey:"password") as? String) == "fixture-only", "original row not migrated")
let signed = try rows("Signed", c)[0]
try require(signed.value(forKey:"certificate") != nil, "old relationship not migrated")
// Simulate two legacy rows referring to one material folder on case-insensitive storage.
_ = try addPair(id.lowercased(),c); _ = try addPair(other,c)
try close(c)
c = try open("FeatherRetirement", true)
try expectError { try Flow.commit(.all,in:c) }
try counts(c,3,0)
try close(c); c = try open("FeatherRetirement")
try expectError { try Flow.commit(.all,in:c,cancelled:{ true }) }
try counts(c,3,0)
let rowsBefore = try rows("CertificatePair", c)
let original = rowsBefore.first { ($0.value(forKey:"uuid") as? String) == id }!.objectID
try Flow.update(.nickname("fixture name"),objectID:original,id:id,in:c)
// Keep a stale UI object while another context commits. Fresh authorisation checks
// must refuse the now-revoked row, without relying on a view refresh.
try Flow.checkSigningRow(original,id:id,in:c,now:Date(timeIntervalSince1970:1))
// The migrated original still owns a legacy password. A different fresh row
// has no legacy value. Neither is changed by the add-only repair preflight.
try expectError { try Flow.checkSigningRow(original,id:id,in:c,now:Date(timeIntervalSince1970:1),requireNoLegacyPassword:true) }
let sharedNoLegacy=rowsBefore.first { ($0.value(forKey:"uuid") as? String)==id.lowercased() }!.objectID
try expectError {try Flow.checkSigningRow(sharedNoLegacy,id:id.lowercased(),in:c,now:Date(timeIntervalSince1970:1),requireNoLegacyPassword:true)}
let noLegacyID=rowsBefore.first { ($0.value(forKey:"uuid") as? String) == other }!.objectID
try Flow.checkSigningRow(noLegacyID,id:other,in:c,now:Date(timeIntervalSince1970:1),requireNoLegacyPassword:true)
try expectError { try Flow.checkSigningRow(original,id:id,in:c,now:Date.distantFuture) }
_ = try c.viewContext.existingObject(with: original).value(forKey:"revoked")
try Flow.update(.revoked,objectID:original,id:id,in:c)
try expectError { try Flow.checkSigningRow(original,id:id,in:c,now:Date(timeIntervalSince1970:1)) }

try Flow.commit(.one(original),in:c)
try expectError { try Flow.update(.revoked,objectID:original,id:id,in:c) }
try counts(c,2,1)
try require(try rows("Signed",c)[0].value(forKey:"certificate") == nil, "signed version not nullified")
try expectError { try Flow.checkNewIdentity(id, in:c) }
try expectError { try Flow.checkLiveRow(original, id:id, in:c) }
try expectError { try Flow.checkSigningRow(original, id:id, in:c,now:Date(timeIntervalSince1970:1)) }
var secrets = Set([id,id.lowercased(),other])
let files = base.appendingPathComponent("mock-materials")
try fm.createDirectory(at:files,withIntermediateDirectories:false)
for value in Set(secrets.map { $0.lowercased() }) {
    try Data([1,2,3]).write(to:files.appendingPathComponent(value))
}
var cleaned = 0
func removeFiles(_ value:String) throws {
    let url = files.appendingPathComponent(value.lowercased())
    if fm.fileExists(atPath:url.path) { try fm.removeItem(at:url) }
    cleaned += 1
}
func removeSecret(_ value:String) throws { secrets.remove(value) }
try Flow.drain(c,removeFiles:removeFiles,removeSecret:removeSecret)
try require(cleaned == 0 && secrets.count == 3, "material shared by a live row was removed")
// Invalid UUID anywhere makes the entire batch rollback without creating new receipts.
let invalid = try addPair("invalid-id",c)
try expectError { try Flow.commit(.all,in:c) }; try counts(c,3,1)
let invalidRow = try c.viewContext.existingObject(with:invalid)
c.viewContext.delete(invalidRow); try c.viewContext.save()
try Flow.commit(.all,in:c)
try counts(c,0,3)
try close(c); c = try open("FeatherRetirement")  // interrupted after real commit
try expectError { try Flow.drain(c,removeFiles:removeFiles,removeSecret:{ _ in throw Fail.injected }) }
try counts(c,0,3)
try require(secrets.count == 3, "mock keychain should still be locked")
try close(c); c = try open("FeatherRetirement")
try Flow.drain(c,removeFiles:{ value in
    let finished = DispatchSemaphore(value:0)
    DispatchQueue.global().async {
        do { try Flow.whileIdle { }; fatalError("import raced with cleanup") }
        catch Flow.Failure.identityInUse { finished.signal() }
        catch { fatalError("mutation lock did not isolate cleanup") }
    }
    try require(finished.wait(timeout:.now()+3) == .success, "concurrent importer waited on cleanup")
    try removeFiles(value)
},removeSecret:removeSecret)
try Flow.drain(c,removeFiles:removeFiles,removeSecret:removeSecret)
try counts(c,0,0)
try require(secrets.isEmpty && (try fm.contentsOfDirectory(atPath:files.path)).isEmpty, "cleanup unfinished")
try require(try rows("Signed",c).count == 1, "signed app removed by certificate cleanup")
// No sweep, no auto-deleting an unreferenced/partially imported credential UUID
// solely because it lacks a DB row. Actual private credentials are never read.
let unrelated = UUID().uuidString
let untouched = files.appendingPathComponent(unrelated)
try Data([8,7,6]).write(to:untouched)
var unregisteredSecret = true
try Flow.drain(c,removeFiles:{_ in throw Fail.injected},removeSecret:{ _ in unregisteredSecret=false })
let preserved = try Data(contentsOf:untouched)
try require(preserved==Data([8,7,6]) && unregisteredSecret,"outbox acquired an unrelated material")

try close(c)
print("PASS compiled old/current app models + real SQLite migration, read-only save rollback, cancelled/all-or-none batch, shared reference, signed relationship, crash/reopen, locked dummy cleanup replay and idempotency")
