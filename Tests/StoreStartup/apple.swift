// Runs only with genuine Apple Core Data, using disposable user-independent stores.
import CoreData
import Foundation
import Darwin

struct FixtureFailure: Error { let label:String }
func check(_ predicate:@autoclosure () throws->Bool,_ label:String)throws {
	if try !predicate() { throw FixtureFailure(label:label) }
}
@main struct Suite {
	static func make(_ url:URL, incompatible: Bool = false) -> NSPersistentContainer {
		let model=NSManagedObjectModel(), row=NSEntityDescription(), value=NSAttributeDescription()
		row.name="Probe"; row.managedObjectClassName="NSManagedObject"
		value.name=incompatible ? "differentRequiredValue" : "value"
		value.attributeType=incompatible ? .integer64AttributeType : .stringAttributeType
		value.isOptional=false; row.properties=[value];model.entities=[row]
		let container=NSPersistentContainer(name:"Probe",managedObjectModel:model)
		let d=NSPersistentStoreDescription(url:url)
		d.shouldMigrateStoreAutomatically=false;d.shouldInferMappingModelAutomatically=false
		container.persistentStoreDescriptions=[d];return container
	}
	static func open(_ loader:SameLibraryStore) async -> Result<Void,LibraryOpenProblem> {
		await withCheckedContinuation { continuation in loader.open { continuation.resume(returning:$0) } }
	}
	static func unmount(_ container:NSPersistentContainer)throws {
		for store in container.persistentStoreCoordinator.persistentStores { try container.persistentStoreCoordinator.remove(store) }
	}
	static func moveSQLite(_ url:URL,_ dest:URL)throws {
		for suffix in ["","-wal","-shm","-journal"] {
			let source=URL(fileURLWithPath:url.path+suffix)
			if FileManager.default.fileExists(atPath:source.path) {
				try FileManager.default.moveItem(at:source,to:URL(fileURLWithPath:dest.path+suffix))
			}
		}
	}
	@MainActor static func main() async throws {
		// Child writes a sentinel with a real Core Data save, then exits before
		// the container is unmounted. Never accept a real library from the CLI.
		let args = CommandLine.arguments
		if args.count == 4 && args[1] == "--seed-and-exit" {
			let db = URL(fileURLWithPath:args[2]).standardizedFileURL
			let parent = db.deletingLastPathComponent()
			guard db.lastPathComponent == "Original.sqlite", parent.lastPathComponent.hasPrefix("Feather-Apple-store-"),
				parent.deletingLastPathComponent().resolvingSymlinksInPath().path == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path,
				!FileManager.default.fileExists(atPath:db.path), UUID(uuidString:args[3]) != nil else {
				throw FixtureFailure(label:"expected a fresh, disposable Apple fixture")
			}
			let c = make(db)
			try await open(SameLibraryStore(container:c,legacyRoots:[])).get()
			let value=NSEntityDescription.insertNewObject(forEntityName:"Probe",into:c.viewContext)
			value.setValue(args[3],forKey:"value"); try c.viewContext.save()
			Darwin._exit(33) // no cleanup, no reset, no unmount
		}
		let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("Feather-Apple-store-"+UUID().uuidString)
		try fm.createDirectory(at:root,withIntermediateDirectories:false);defer{try? fm.removeItem(at:root)}
		let old=root.appendingPathComponent("Original.sqlite"),hold=root.appendingPathComponent("Paused.sqlite")
		let secondDir=root.appendingPathComponent("other")
		try fm.createDirectory(at:secondDir,withIntermediateDirectories:false)
		let foreign=secondDir.appendingPathComponent("Other.sqlite")
		let marker=UUID().uuidString
		let child=Process()
		child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL
		child.arguments=["--seed-and-exit",old.path,marker]
		try child.run(); child.waitUntilExit()
		try check(child.terminationReason == .exit && child.terminationStatus == 33,"child did not reach post-commit crash boundary")
		do {
			let c=make(old)
			try await open(SameLibraryStore(container:c,legacyRoots:[])).get()
			let recovered=try c.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName:"Probe"))
			try check(recovered.count == 1 && recovered[0].value(forKey:"value") as? String == marker,
				"first process death lost or duplicated its committed row")
			c.viewContext.reset(); try unmount(c)
		}
		do {
			let foreignC=make(foreign)
			try await open(SameLibraryStore(container:foreignC,legacyRoots:[])).get();try unmount(foreignC)
		}
		try moveSQLite(old,hold)
		let retry=make(old),loader=SameLibraryStore(container:retry,legacyRoots:[])
		if case let .failure(issue)=await open(loader) { try check(issue.kind == .missing,"missing known store") }
		else { throw FixtureFailure(label:"missing store unexpectedly mounted") }
		try check(!fm.fileExists(atPath:old.path) && retry.persistentStoreCoordinator.persistentStores.isEmpty,"no fallback creation")
		try moveSQLite(foreign,old)
		if case let .failure(issue)=await open(loader) { try check(issue.kind == .identity,"foreign UUID rejected") }
		else { throw FixtureFailure(label:"different store unexpectedly opened") }
		try check(retry.persistentStoreCoordinator.persistentStores.isEmpty,"different store must not mount")
		try moveSQLite(old,foreign);try moveSQLite(hold,old)
		let wrongModel=make(old,incompatible:true)
		if case .success=await open(SameLibraryStore(container:wrongModel,legacyRoots:[])) { throw FixtureFailure(label:"incompatible schema accepted") }
		try check(wrongModel.persistentStoreCoordinator.persistentStores.isEmpty,"failed model did not mount fallback")
		try await open(loader).get()
		let rows=try retry.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName:"Probe"))
		try check(rows.count == 1 && rows[0].value(forKey:"value") as? String == marker,"exact original row preserved once")
		try unmount(retry)
		print("PASS: real Core Data process death after save, SQLite startup, absent pinned file, alternate real SQLite UUID, incompatible model rejection, same-loader retry preserves unique original row")
	}
}
