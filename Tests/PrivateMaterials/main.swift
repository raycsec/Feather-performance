import Foundation
#if canImport(CoreData)
import CoreData
#endif
let fm = FileManager.default, base = fm.temporaryDirectory.appendingPathComponent("FeatherSynthetic-" + UUID().uuidString)
defer { try? fm.removeItem(at: base) }
func dir(_ url: URL) throws { try fm.createDirectory(at:url,withIntermediateDirectories:true) }
func path(_ u: URL,_ n:String) -> URL { u.appendingPathComponent(n) }
func exists(_ u:URL)->Bool { fm.fileExists(atPath:u.path) }
func put(_ u:URL,_ s:String) throws { try Data(s.utf8).write(to:u) }
func eq(_ u:URL,_ s:String) throws -> Bool { try Data(contentsOf:u) == Data(s.utf8) }
enum Failure: Error { case unexpected, injected }
func check(_ p:@autoclosure () throws -> Bool,_ msg:String) throws {
	guard try p() else { fatalError(msg) }
}
// Failure to even read a selected item is not an integrity, keychain or password event.
var attemptedProfile=false
do { _=try CertificateSourceReadError.readPair(key:{throw Failure.injected},profile:{attemptedProfile=true;return Data()}); throw Failure.unexpected }
catch CertificateSourceReadError.identity {}
try check(!attemptedProfile,"do not read the second selection after a missing identity")
do { _=try CertificateSourceReadError.readPair(key:{Data([1])},profile:{throw Failure.injected}); throw Failure.unexpected }
catch CertificateSourceReadError.profile {}
do { _=try CertificateSourceReadError.readPair(key:{throw CancellationError()},profile:{Data()}); throw Failure.unexpected }
catch is CancellationError {}
let inputPair=try CertificateSourceReadError.readPair(key:{Data([1])},profile:{Data([2])})
try check(inputPair.key==Data([1]) && inputPair.profile==Data([2]),"both original selected values must survive")
let docs = path(base,"Documents"), support = path(base,"Library/Application Support")
try dir(docs)
let store = PrivateMaterialMigration(documents:docs,support:support), id = UUID().uuidString
let old = path(docs,"Certificates/" + id)
try dir(old); try put(path(old,"fixture.p12"),"synthetic-p12"); try put(path(old,"fixture.mobileprovision"),"synthetic-profile")
try put(path(docs,"pairingFile.plist"),"synthetic-pair")
try dir(path(docs,"OTAIdentity")); try put(path(docs,"OTAIdentity/private-key.pem"),"synthetic-key")
try put(path(docs,"OTAIdentity/chain.pem"),"synthetic-chain"); try put(path(docs,"server.pem"),"untrusted")
try put(path(docs,"other.p12"),"preserve")
DispatchQueue.concurrentPerform(iterations:8) { _ in try! store.prepare() }
try check(!store.issues && !exists(old),"atomic concurrent first launch")
try check(try eq(path(store.privateDirectory(id),"fixture.p12"),"synthetic-p12"),"same DB UUID")
try check(try eq(URL(fileURLWithPath:store.pairingPath()),"synthetic-pair"),"pairing path")
do { try store.replacePairing(Data("invalid-fixture".utf8), validate:{ _ in false }); throw Failure.unexpected }
catch Failure.unexpected { throw Failure.unexpected } catch {}
try check(try eq(URL(fileURLWithPath:store.pairingPath()),"synthetic-pair"),"a rejected new selection cannot remove the working private pair")
try check(try eq(path(store.root,"LegacyUntrusted/server.pem"),"untrusted"),"no legacy trust")
try check(try eq(path(store.root,"OTAIdentity/chain.pem"),"synthetic-chain"),"manual pair")
try check(try eq(path(docs,"other.p12"),"preserve"),"never sweep picker inputs")
try check((try fm.attributesOfItem(atPath:path(store.root,"pairingFile.plist").path)[.posixPermissions] as? NSNumber)?.intValue == 0o600,"private file")

try put(path(docs,"pairingFile.plist"),"different")
let half = path(docs,"Certificates/" + UUID().uuidString)
try dir(half); try put(path(half,"only.p12"),"incomplete")
let outside = path(base,"sentinel"); try put(outside,"unrelated")
try fm.createSymbolicLink(at:path(docs,"server.crt"),withDestinationURL:outside)
let retry = PrivateMaterialMigration(documents:docs,support:support)
try retry.prepare()
try check(retry.issues && (try eq(path(docs,"pairingFile.plist"),"different")),"conflicting public input preserved")
try check(try eq(URL(fileURLWithPath:retry.pairingPath()),"synthetic-pair"),"working private identity not replaced")
try check(exists(half) && !exists(path(store.root,"LegacyUntrusted/server.crt")),"do not follow symlinks or publish partial groups")
try check(try eq(outside,"unrelated"),"sentinel preserved")
do { try retry.deleteCertificates(id); throw Failure.unexpected } catch Failure.unexpected { throw Failure.unexpected } catch {}
try check(exists(path(store.root,"Certificates/" + id)),"do not reset unresolved migration")
let blocked = path(base,"blocked"); try dir(blocked)
try fm.createSymbolicLink(at:path(blocked,"FeatherPrivate"),withDestinationURL:docs)
do { try PrivateMaterialMigration(documents:docs,support:blocked).prepare(); throw Failure.unexpected } catch Failure.unexpected { throw Failure.unexpected } catch {}
try check(!exists(path(docs,".recovery")),"private root does not follow link")
// Crash after renaming public original into protected recovery. Changed original restored only if vacant.
try put(path(store.root,".recovery/server.pem"),"new-input")
try PrivateMaterialMigration(documents:docs,support:support).prepare()
try check(try eq(path(docs,"server.pem"),"new-input"),"do not delete changed original on recovery")
try check(try eq(path(store.root,"LegacyUntrusted/server.pem"),"untrusted"),"do not overwrite known copy")

// No authorized empty password may be inferred from a missing item.
do {
    _=try SecretMigration.resolve(legacy:nil,read:{nil},insert:{_ in throw Failure.unexpected},retire:{throw Failure.unexpected})
    throw Failure.unexpected
} catch CredentialError.missing {}
let explicitEmpty=try SecretMigration.resolve(legacy:nil,read:{Data()},insert:{_ in throw Failure.unexpected},retire:{throw Failure.unexpected})
try check(explicitEmpty.isEmpty,"explicitly stored empty password was available")
var row: String? = "synthetic", item:Data?
func resolve(_ locked:Bool,_ failSave:Bool) throws -> String {
	try SecretMigration.resolve(legacy:row,read:{ if locked { throw Failure.injected }; return item },
		insert:{ item = $0 },retire:{ if failSave { throw Failure.injected }; row = nil })
}
do { _ = try resolve(true,false); throw Failure.unexpected } catch Failure.injected {}
try check(row != nil && item == nil,"locked keychain does not clear old row")
do { _ = try resolve(false,true); throw Failure.unexpected } catch Failure.injected {}
try check(row != nil && item == Data("synthetic".utf8),"DB commit failure keeps both")
try check(try resolve(false,false) == "synthetic" && row == nil,"recover idempotently")
row = "conflict"
do { _ = try resolve(false,false); throw Failure.unexpected } catch CredentialError.conflict {}
try check(row == "conflict" && item == Data("synthetic".utf8),"do not overwrite either password")
#if canImport(CoreData)
// Real legacy SQLite persistence, fully synthetic in a temporary directory. No real Keychain entries.
let model = NSManagedObjectModel(), entity = NSEntityDescription()
entity.name = "CertificatePair"; entity.managedObjectClassName = "NSManagedObject"
entity.properties = ["uuid","password","nickname"].map { name in
	let a = NSAttributeDescription(); a.name = name; a.attributeType = .stringAttributeType; a.isOptional = true; return a
}
model.entities = [entity]
let sqlite = path(base,"test.sqlite")
func context() throws -> NSManagedObjectContext {
	let p = NSPersistentStoreCoordinator(managedObjectModel:model)
	try p.addPersistentStore(ofType:NSSQLiteStoreType,configurationName:nil,at:sqlite,options:nil)
	let c = NSManagedObjectContext(concurrencyType:.mainQueueConcurrencyType); c.persistentStoreCoordinator = p; return c
}
func seed() throws {
	let c = try context(), record = NSEntityDescription.insertNewObject(forEntityName:"CertificatePair",into:c)
	record.setValue(id,forKey:"uuid"); record.setValue("fixture",forKey:"password"); record.setValue("keep",forKey:"nickname")
	try c.save()
}
try seed()
let current = try context(), request = NSFetchRequest<NSManagedObject>(entityName:"CertificatePair"), saved = try current.fetch(request)[0]
var memory: Data?
_ = try SecretMigration.resolve(legacy:saved.value(forKey:"password") as? String,read:{ memory },insert:{ memory = $0 },
	retire:{ saved.setValue(nil,forKey:"password"); try current.save() })
let finalContext = try context(), reopened = try finalContext.fetch(request)[0]
try check(reopened.value(forKey:"uuid") as? String == id && reopened.value(forKey:"password") == nil &&
	reopened.value(forKey:"nickname") as? String == "keep", "SQLite compatibility")
#endif
print("PASS: synthetic private migration, recovery, permissions, collision, concurrent access and credential retirement")
