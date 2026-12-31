import Foundation

struct CheckFailed: Error {}
func check(_ value: @autoclosure () throws -> Bool) throws { if try !value() { throw CheckFailed() } }
@main struct Test {
	static func main() throws {
		var gate = LibraryOpenGate()
		try check(gate.request(.launch,protected:false) == nil && !gate.ready)
		let first = gate.request(.unlock,protected:true)!
		try check(gate.request(.userRetry,protected:true) == nil)
		gate.finish(first,result:.failure(.init(.full)),protected:true)
		for _ in 0..<1000 { try check(gate.request(.unlock,protected:true) == nil) }
		let second = gate.request(.userRetry,protected:true)!
		gate.finish(first,result:.success(()),protected:true)
		try check(!gate.ready)
		gate.finish(second,result:.success(()),protected:false)
		try check(!gate.ready)
		let unlocked=gate.request(.unlock,protected:true)!
		gate.finish(unlocked,result:.success(()),protected:true)
		try check(gate.ready)
		let full = NSError(domain:NSCocoaErrorDomain,code:134080,userInfo:[NSUnderlyingErrorKey:NSError(domain:NSPOSIXErrorDomain,code:Int(ENOSPC))])
		try check(LibraryOpenProblem.classify(full).kind == .full)
        var receiptAdmission = InboxStoreAdmission()
        let arrival = ContinuousClock.now, opening = LibraryOpenGate.Phase.opening(UUID())
        let end = arrival.advanced(by:.seconds(8))
        receiptAdmission.opened(at:arrival)
        try check(receiptAdmission.observe(opening,protected:true,at:arrival) == .awaitOpen(end))
        try check(receiptAdmission.observe(.ready,protected:true,at:arrival.advanced(by:.seconds(1))) == .admit)
        try check(receiptAdmission.observe(.ready,protected:true,at:arrival) == .ignore) // duplicate ready
        receiptAdmission.opened(at:arrival); receiptAdmission.closed() // OS expiry while opening
        try check(receiptAdmission.observe(.ready,protected:true,at:arrival) == .ignore)
        receiptAdmission.opened(at:arrival)
        try check(receiptAdmission.observe(.ready,protected:true,at:end) == .reject) // app was suspended
        receiptAdmission.opened(at:arrival)
        try check(receiptAdmission.observe(.unavailable(.init(.invalid)),protected:true,at:arrival) == .reject)
        try check(receiptAdmission.observe(.ready,protected:true,at:arrival) == .ignore)
        receiptAdmission.opened(at:arrival)
        try check(receiptAdmission.observe(.ready,protected:false,at:arrival) == .reject)
        print("PASS: bounded single-use background grant admission; late/expired, failed and protected attempts cannot consume receipts")
		let fm=FileManager.default
		let dir = fm.temporaryDirectory.appendingPathComponent("Feather-synthetic-store-"+UUID().uuidString)
		try fm.createDirectory(at:dir,withIntermediateDirectories:false)
		defer { try? fm.removeItem(at:dir) }
		let db = dir.appendingPathComponent("Original.sqlite"), evidence = dir.appendingPathComponent("Unsigned")
		let guardFile = LibraryStorePresence(sqlite:db,legacyRoots:[evidence])
		try guardFile.preflight()
		try check(!fm.fileExists(atPath:db.path))
		let side = URL(fileURLWithPath:db.path+"-wal")
		try Data("existing original sidecar".utf8).write(to:side)
		do { try guardFile.preflight(); throw CheckFailed() } catch let e as LibraryOpenProblem { try check(e.kind == .missing) }
		try check(try Data(contentsOf:side) == Data("existing original sidecar".utf8))
		try fm.removeItem(at:side)
		try fm.createDirectory(at:evidence,withIntermediateDirectories:false)
		try Data("owned".utf8).write(to:evidence.appendingPathComponent("sample"))
		do { try guardFile.preflight(); throw CheckFailed() } catch let e as LibraryOpenProblem { try check(e.kind == .missing) }
		try Data("synthetic original".utf8).write(to:db);try guardFile.preflight()
		let id=UUID();try guardFile.confirm(identity:id);try check(try guardFile.pinnedIdentity() == id)
		do { try guardFile.confirm(identity:UUID()); throw CheckFailed() } catch let e as LibraryOpenProblem { try check(e.kind == .identity) }
		try check(try Data(contentsOf:db) == Data("synthetic original".utf8))
		try fm.removeItem(at:db);try fm.removeItem(at:evidence)
		do { try guardFile.preflight(); throw CheckFailed() } catch let e as LibraryOpenProblem { try check(e.kind == .missing) }
		try check(!fm.fileExists(atPath:db.path))
		do { try guardFile.requireExistingFile(); throw CheckFailed() } catch let e as LibraryOpenProblem { try check(e.kind == .missing) }
		// Real SQLite error/full rollback without exhausting the host volume;
		// run the production guard against that file while removed and restored.
		let sqlRoot = dir.appendingPathComponent("sqlite-fixture")
		try fm.createDirectory(at:sqlRoot,withIntermediateDirectories:false)
		let sql = sqlRoot.appendingPathComponent("Probe.sqlite"), held = sqlRoot.appendingPathComponent("Held.sqlite")
		let sentinel = UUID().uuidString, pin = UUID()
		guard CommandLine.arguments.count == 2 else { throw CheckFailed() }
		func fixture(_ action: String) throws {
			let child = Process(); child.executableURL = URL(fileURLWithPath:"/usr/bin/env")
			child.arguments = ["python3",CommandLine.arguments[1],action,sql.path,sentinel]
			try child.run(); child.waitUntilExit(); try check(child.terminationStatus == 0)
		}
		try fixture("create")
		try check(LibraryOpenProblem.classify(NSError(domain:"NSSQLiteErrorDomain",code:13)).kind == .full)
		let guardReal = LibraryStorePresence(sqlite:sql,legacyRoots:[])
		try guardReal.preflight(); try guardReal.confirm(identity:pin)
		try fm.moveItem(at:sql,to:held)
		do { try guardReal.preflight(); throw CheckFailed() } catch let e as LibraryOpenProblem { try check(e.kind == .missing) }
		try check(!fm.fileExists(atPath:sql.path))
		try fm.moveItem(at:held,to:sql);try guardReal.preflight();try check(try guardReal.pinnedIdentity() == pin)
		try fixture("verify")
		print("PASS: actual SQLITE_FULL(13) with a bounded temporary database, no replacement during failed open, exact sentinel and integrity preserved through restoration")
		print("PASS: production startup state; single-flight, protected/full, actual POSIX marker, lost/foreign database fail closed, no empty filesystem replacement")
	}
}
