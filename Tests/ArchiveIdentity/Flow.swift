// Actual production index, kernel lock, coordinated descriptor and ZIP64 decoder.
// An isolated local catalog stands in for the app's Core Data + snapshot CAS.
import Foundation

func digest(_ data: Data) throws -> String {
	var bytes = [UInt8](repeating:0,count:32)
	guard data.withUnsafeBytes({ FAIDigestBytes($0.baseAddress,UInt32($0.count),&bytes) }) == 0 else {
		throw ArchiveIdentityError.unavailable
	}
	return bytes.map { String(format:"%02x",$0) }.joined()
}
func hashFile(_ url: URL) throws -> String {
	guard let f = url.withUnsafeFileSystemRepresentation({ FAIOpen($0) }) else { throw ArchiveIdentityError.unavailable }
	defer { FAIClose(f) }
	var out = [UInt8](repeating:0,count:32), size: UInt64 = 0
	guard FAIFingerprint(f,&out,&size,65536,nil,nil)==0 else { throw ArchiveIdentityError.changed }
	return out.map { String(format:"%02x",$0) }.joined()
}
actor TestCatalog {
	// Real production snapshot capture/validation on a dedicated test root.
	// Only the application-specific Core Data query is represented in memory.
	private let cas:URL
	private var versions = [UUID:URL]()
	private var extracts=0
	init(cas:URL){self.cas=cas}
	private func operation(_ op:Int32,_ id:UUID,_ source:URL?=nil) throws -> String{
		var stats=FSSnapshotStats()
		let code=fs_snapshot(op,cas.path,id.uuidString.lowercased(),source?.path,nil,nil,nil,&stats)
		guard code==0 else{throw NSError(domain:NSPOSIXErrorDomain,code:Int(code))}
		return withUnsafeBytes(of:&stats.manifest_sha256){String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)}
	}
	func counted(){extracts+=1}
	func count()->Int{extracts}
	func register(_ id:UUID,_ tree:URL)throws->String{
		let token=try operation(Int32(FS_CAPTURE),id,tree.appendingPathComponent("Payload/Fixture.app"))
		versions[id]=tree
		return token
	}
	func valid(_ receipt:ArchiveImportReceipt)throws->Bool{
		guard let tree=versions[receipt.versionID],
			  FileManager.default.fileExists(atPath:tree.appendingPathComponent("Payload/Fixture.app/Info.plist").path)
		else{return false}
		return try operation(Int32(FS_VALIDATE),receipt.versionID)==receipt.manifestSHA256
	}
	func location(_ id:UUID)->URL?{versions[id]}
	func replaceForRollback(_ id:UUID)throws{
		guard let tree=versions[id] else{throw ArchiveIdentityError.unavailable}
		_=try operation(Int32(FS_DELETE),id)
		_=try operation(Int32(FS_CAPTURE),id,tree.appendingPathComponent("Payload/Fixture.app"))
	}
	func forget(_ id:UUID){versions[id]=nil}
}
final class Flag: @unchecked Sendable {
	let lock=NSLock(); private var b=false
	func set(){lock.lock();b=true;lock.unlock()}
	func get()->Bool{lock.lock();defer{lock.unlock()};return b}
}
final class PinReference: @unchecked Sendable {
	let lock=NSLock(); private var value:ArchivePinnedSource?
	func set(_ p:ArchivePinnedSource){lock.lock();value=p;lock.unlock()}
	func get()->ArchivePinnedSource?{lock.lock();defer{lock.unlock()};return value}
}
final class Meter: @unchecked Sendable {
	let lock=NSLock(); private var pairs=[(Int64,Int64)]()
	func record(_ done:Int64,_ total:Int64){lock.lock();pairs.append((done,total));lock.unlock()}
	func audited(_ bytes:Int64)->Bool{
		lock.lock(); defer{lock.unlock()}
		guard pairs.first?.0==0,pairs.last?.0==bytes else{return false}
		return pairs.allSatisfy{$0.1==bytes && $0.0<=bytes} &&
			zip(pairs,pairs.dropFirst()).allSatisfy{$0.0.0 <= $0.1.0}
	}
}
struct Harness: Sendable {
	let index:ArchiveImportIndex
	let catalog:TestCatalog
	let work:URL
	func run(_ source:URL) async throws -> UUID {
		let id=UUID(), stage=work.appendingPathComponent(id.uuidString)
		let meter=Meter()
		let size=try source.resourceValues(forKeys:[.fileSizeKey]).fileSize!
		let choice=try await index.resolve(source:source,hashProgress:{meter.record($0,$1)},isCancelled:{false},
			validate:{try await catalog.valid($0)},extract:{ pinned in
				await catalog.counted()
				try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:true)
				try await pinned.extract(to:stage,progress:{_,_ in},isCancelled:{false})
			})
		precondition(meter.audited(Int64(size)))
		switch choice{
		case .reused(let receipt): return receipt.versionID
		case .extracted(let reservation):
			defer{reservation.close()}
			// Hold the reservation after source access ends, through the
			// simulated durable projection + DB commit.
			try await Task.sleep(nanoseconds:40_000_000)
			let root=try await catalog.register(id,stage)
			try reservation.publish(versionID:id,manifestSHA256:root)
			return id
		}
	}
}
@main struct Test {
	static func main() async throws {
		let fm=FileManager.default
		let work=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
		let original=work.appendingPathComponent("original.ipa"), other=work.appendingPathComponent("different.ipa")
		let expected=try String(contentsOf:work.appendingPathComponent("expected.sha"),encoding:.utf8)
		precondition(try! hashFile(original)==expected)
		let copy=work.appendingPathComponent("same-content-other-path.ipa")
		try fm.copyItem(at:original,to:copy)
		let age=Date(timeIntervalSince1970:1600000000)
		for url in [original,other] { try fm.setAttributes([.modificationDate:age],ofItemAtPath:url.path) }
		let root=work.appendingPathComponent("index"),catalog=TestCatalog(cas:work.appendingPathComponent("real-snapshots"))
		let h=Harness(index:ArchiveImportIndex(root:root),catalog:catalog,work:work)
		var ids=[UUID]()
		try await withThrowingTaskGroup(of:UUID.self){ group in
			for i in 0..<4{ group.addTask{try await h.run(i%2==0 ? original:copy)} }
			for try await result in group{ids.append(result)}
		}
		var count=await catalog.count()
		precondition(Set(ids).count==1 && count==1)
		let a=ids[0]
		let again=try await h.run(copy)
		precondition(a==again)
		let b=try await h.run(other)
		count=await catalog.count()
		precondition(a != b && count==2)
		print("PASS: four simultaneous same-byte callers on two paths extract once; sequential exact reuse; same size/mtime different bytes extract separately")

		// Same original checksum but rolled-back projection: validated
		// snapshot bytes no longer match the receipt. Keep the old version.
		let loc=await catalog.location(a)!
		try Data("locally changed projection".utf8).write(to:loc.appendingPathComponent("Payload/Fixture.app/Info.plist"))
		try await catalog.replaceForRollback(a)
		let rolled=try await h.run(original)
		precondition(rolled != a)
		await catalog.forget(rolled)
		let recreated=try await h.run(original)
		precondition(recreated != rolled)
		let records=root.appendingPathComponent("records")
		let firstRecord=try fm.contentsOfDirectory(at:records,includingPropertiesForKeys:nil).first{$0.lastPathComponent.hasPrefix(expected+"-")}!
		try Data("{truncated".utf8).write(to:firstRecord)
		let healed=try await h.run(copy)
		precondition(healed != recreated)
		let otherKey=try hashFile(other)
		let wrong=try fm.contentsOfDirectory(at:records,includingPropertiesForKeys:nil).first{$0.lastPathComponent.hasPrefix(otherKey+"-")}!
		try Data(contentsOf:wrong).write(to:firstRecord)
		let corrected=try await h.run(original)
		precondition(corrected != b && corrected != healed)
		let record=try JSONDecoder().decode(ArchiveImportReceipt.self,from:Data(contentsOf:firstRecord))
		precondition(record.original.sha256==expected && record.versionID==corrected)
		print("PASS: real CAS root rollback under same UUID, deleted catalog row, truncated receipt and cross-key receipt cannot be reused")

		// No pathname handoff between hashing and decompression. A replacement
		// in the live verifier must fail before the extract callback runs.
		let mutable=work.appendingPathComponent("changing.ipa"), old=work.appendingPathComponent("old.ipa")
		try fm.copyItem(at:original,to:mutable)
		let forbidden=Flag()
		do {
			_ = try await h.index.resolve(source:mutable,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in
				try fm.moveItem(at:mutable,to:old);try fm.copyItem(at:other,to:mutable);return false
			},extract:{_ in forbidden.set()})
			fatalError("source replacement was accepted")
		} catch ArchiveIdentityError.changed {precondition(!forbidden.get())}
		// Failure after extraction starts must not publish a receipt.
		struct Injected: Error {}
		let index2=ArchiveImportIndex(root:work.appendingPathComponent("index2"))
		do {
			_ = try await index2.resolve(source:original,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in false},extract:{_ in throw Injected()})
			fatalError("injected failure ignored")
		} catch is Injected {}
		let heldPin=PinReference(), staged=work.appendingPathComponent("owner-out")
		try fm.createDirectory(at:staged,withIntermediateDirectories:true)
		let owner=try await index2.resolve(source:original,hashProgress:{_,_ in},isCancelled:{false},validate:{_ in false},extract:{pin in
			heldPin.set(pin);try await pin.extract(to:staged,progress:{_,_ in},isCancelled:{false})
		})
		guard case .extracted(let lease)=owner else {fatalError("failed owner published")}
		let hashFinished=Flag(), waiterExtracted=Flag()
		let waiter=Task {
			try await index2.resolve(source:copy,hashProgress:{done,total in if done>0 && done==total {hashFinished.set()}},
				isCancelled:{false},validate:{_ in false},extract:{_ in waiterExtracted.set()})
		}
		for _ in 0..<500 where !hashFinished.get(){ try await Task.sleep(nanoseconds:10_000_000) }
		precondition(hashFinished.get());waiter.cancel()
		do{ _=try await waiter.value;fatalError("cancelled waiter took reservation") }catch is CancellationError{}
		precondition(!waiterExtracted.get());lease.close()
		do{try lease.publish(versionID:UUID(),manifestSHA256:expected); fatalError("closed lease wrote a receipt")}
		catch ArchiveIdentityError.reservationClosed {}
		do {
			try await heldPin.get()!.extract(to:staged,progress:{_,_ in},isCancelled:{false})
			fatalError("expired scope used")
		} catch ArchiveIdentityError.unavailable {}
		let retry=try await Harness(index:index2,catalog:catalog,work:work).run(original)
		let retry2=try await Harness(index:ArchiveImportIndex(root:work.appendingPathComponent("index2")),catalog:catalog,work:work).run(copy)
		precondition(retry==retry2)
		print("PASS: replaced source rejected, failed owner releases, cancelled follower releases, expired scope and closed receipt rejected, index reopened across instances")
	}
}
