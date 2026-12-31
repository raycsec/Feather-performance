// Only disposable original test records, not user credentials or Keychain.
import Foundation
import CoreData

@objc(CertificatePair) final class PreviewCertificate: NSManagedObject {}
@objc(Signed) final class PreviewSigned: NSManagedObject {}
@objc(Imported) final class PreviewImported: NSManagedObject {}
@objc(AltSource) final class PreviewAltSource: NSManagedObject {}
@objc(AppSourceMetadata) final class PreviewMetadata: NSManagedObject {}
enum PreviewFailure: Error { case unmet(String) }
func require(_ v: @autoclosure () throws -> Bool,_ label:String) throws { if try !v() {throw PreviewFailure.unmet(label)} }
@main struct CombinedPreview {
    static func container(_ models:URL,_ model:String,_ url:URL)throws -> NSPersistentContainer {
        guard let m=NSManagedObjectModel(contentsOf:models.appendingPathComponent(model+".mom")) else {throw PreviewFailure.unmet("missing model")}
        let c: NSPersistentContainer
        if ProcessInfo.processInfo.environment["FEATHER_VERIFY_DEFAULT_COMPILED_MODEL"] == "1" && model == "FeatherRetirement" {
            c=NSPersistentContainer(name:"Feather")
            try require(c.managedObjectModel.entityVersionHashesByName == m.entityVersionHashesByName,
                        "default product bundle model differs from explicit current model")
        } else { c=NSPersistentContainer(name:"Feather",managedObjectModel:m) }
        let desc=NSPersistentStoreDescription(url:url)
        desc.shouldMigrateStoreAutomatically=true;desc.shouldInferMappingModelAutomatically=true
        c.persistentStoreDescriptions=[desc];return c
    }
    static func mount(_ loader:SameLibraryStore) async throws {
        let r:Result<Void,LibraryOpenProblem>=await withCheckedContinuation { cc in loader.open { cc.resume(returning:$0) } }
        try r.get()
    }
    @MainActor static func close(_ c:NSPersistentContainer)throws {
        c.viewContext.reset()
        for s in c.persistentStoreCoordinator.persistentStores {try c.persistentStoreCoordinator.remove(s)}
    }
    @MainActor static func main() async throws {
        let model=URL(fileURLWithPath:CommandLine.arguments[1]),dir=URL(fileURLWithPath:CommandLine.arguments[2])
        let db=dir.appendingPathComponent("combined.sqlite"), id=UUID().uuidString
        do {
            let c=try container(model,"Feather",db);try await mount(SameLibraryStore(container:c,legacyRoots:[]))
            let row=NSEntityDescription.insertNewObject(forEntityName:"CertificatePair",into:c.viewContext)
            row.setValue(id,forKey:"uuid");row.setValue(false,forKey:"revoked");row.setValue(false,forKey:"ppQCheck")
            row.setValue(Date(),forKey:"date");row.setValue(Date(),forKey:"expiration");try c.viewContext.save()
            try close(c)
        }
        var keepFake=true
        do {
            let c=try container(model,"FeatherRetirement",db);try await mount(SameLibraryStore(container:c,legacyRoots:[]))
            let req=NSFetchRequest<NSManagedObject>(entityName:"CertificatePair")
            let rows=try c.viewContext.fetch(req)
            try require(rows.count==1 && rows[0].value(forKey:"uuid") as? String == id,"same-store migration lost original")
            try CertificateRetirement.commit(.one(rows[0].objectID),in:c)
            // Interrupt after the durable row/receipt commit, before cleanup.
            try require(keepFake,"unexpected pre-commit cleanup");try close(c)
        }
        do {
            let c=try container(model,"FeatherRetirement",db);try await mount(SameLibraryStore(container:c,legacyRoots:[]))
            let req=NSFetchRequest<NSManagedObject>(entityName:"CertificatePair")
            let pending=NSFetchRequest<NSManagedObject>(entityName:CertificateRetirement.receiptEntity)
            try require(try c.viewContext.count(for:req)==0,"retired row returned")
            try require(try c.viewContext.count(for:pending)==1,"missing durable receipt")
            var fileCalls=0,secretCalls=0
            func files(_ key:String)throws {try require(key==id,"wrong file material");fileCalls+=1}
            func secret(_ key:String)throws {try require(key==id,"wrong secret material");secretCalls+=1;keepFake=false}
            try CertificateRetirement.drain(c,removeFiles:files,removeSecret:secret)
            try CertificateRetirement.drain(c,removeFiles:files,removeSecret:secret)
            c.viewContext.reset()
            try require(!keepFake && fileCalls==1 && secretCalls==1,"non-idempotent synthetic cleanup")
            try require(try c.viewContext.count(for:pending)==0,"unexpected surviving receipt");try close(c)
        }
        print("PASS: actual Apple original store + ready identity + inferred model migration + restart + idempotent removal of synthetic material")
    }
}
