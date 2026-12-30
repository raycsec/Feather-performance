// Executes the actual bounded snapshot reader, ZIP writer and Files exporter.
import Foundation

private final class Probe: @unchecked Sendable {
	let lock=NSLock()
	var built:[SnapshotIPAKey:Int]=[:], samples:[Int:[Int64]]=[:], completed=0
	func start(_ key:SnapshotIPAKey){lock.lock();built[key,default:0]+=1;lock.unlock()}
	func end(){lock.lock();completed+=1;lock.unlock()}
	func progress(_ id:Int,_ n:Int64,_ total:Int64) {
		precondition(n>=0 && n<=total)
		lock.lock();defer{lock.unlock()}
		precondition(samples[id]?.last ?? -1 <= n);samples[id,default:[]].append(n)
	}
	func count(_ k:SnapshotIPAKey)->Int {lock.lock();defer{lock.unlock()};return built[k] ?? 0}
	func counts(_ i:Int)->[Int64] {lock.lock();defer{lock.unlock()};return samples[i] ?? []}
}
private final class Flag: @unchecked Sendable {
	let lock=NSLock();var stop=false
	func cancel(){lock.lock();stop=true;lock.unlock()}
	var cancelled:Bool {lock.lock();defer{lock.unlock()};return stop}
}
@main enum SharedSmoke {
	static func main() async throws {
		let fm=FileManager.default, base=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
		let work=base.appendingPathComponent("tmp"),docs=base.appendingPathComponent("Documents"),store=base.appendingPathComponent("cas")
		for d in [work,docs]{try fm.createDirectory(at:d,withIntermediateDirectories:true)}
		let app=base.appendingPathComponent("Authorized.app")
		try fm.createDirectory(at:app,withIntermediateDirectories:false)
		try Data("fixture".utf8).write(to:app.appendingPathComponent("Info.plist"))
		let payload=Data((0..<262144).map {UInt8(truncatingIfNeeded:$0*7)})
		let big=app.appendingPathComponent("resource")
		precondition(fm.createFile(atPath:big.path,contents:nil));let writer=try FileHandle(forWritingTo:big)
		for _ in 0..<64 {try writer.write(contentsOf:payload)};try writer.close()
		func capture(_ id:UUID)throws -> Int64 {
			var s=FSSnapshotStats()
			precondition(fs_snapshot(Int32(FS_CAPTURE),store.path,id.uuidString.lowercased(),app.path,nil,nil,nil,&s)==0)
			return Int64(s.logical_bytes)
		}
		let v=UUID(),v2=UUID(),logical=try capture(v)
		_ = try capture(v2);try fm.removeItem(at:app)
		let seal=try await SnapshotIPA.generation(store:store,version:v,cancelled:{false})
		let seal2=try await SnapshotIPA.generation(store:store,version:v2,cancelled:{false})
		let k=SnapshotIPAKey(version:v,generation:seal,compression:0,signedRow:false)
		let p=Probe()
		let pool=SharedSnapshotIPA(root:work) { key,url,progress,stop in
			p.start(key);defer{p.end()}
			// Deterministic barrier to exercise pre-admission, last cancellation, late
			// join and overlapping builds; output is still produced by real native code.
			for _ in 0..<20 {if stop(){throw CancellationError()};try await Task.sleep(nanoseconds:5_000_000)}
			try await SnapshotIPA.write(store:store,version:key.version,generation:key.generation,to:url,
				compression:key.compression,progress:progress,isCancelled:stop)
		}
		let n=12, flags=(0..<12).map{ _ in Flag() },t=(0..<12).map{ _ in pool.reserve(k) }
		let tick=ProcessInfo.processInfo.systemUptime
		let jobs=(0..<n-1).map { i in Task {
			try await t[i].package(progress:{p.progress(i,$0,$1)},cancelled:{flags[i].cancelled})
		} }
		while p.count(k)==0 {try await Task.sleep(nanoseconds:1_000_000)}
		flags[0].cancel();jobs[1].cancel()
		for i in [0,1] { do {_ = try await jobs[i].value;preconditionFailure("cancelled consumer received URL")}catch is CancellationError{}}
		let first=try await jobs[2].value
		for i in 2..<n-1 {
			let got=try await jobs[i].value
			precondition(got==first && p.counts(i).last==logical)
		}
		// Last queued subscriber was reserved BEFORE I/O admission; obtains
		// final real byte sample and same file even with one scheduler slot.
		let queued=try await t[n-1].package(progress:{p.progress(n-1,$0,$1)},cancelled:{false})
		precondition(queued==first && p.counts(n-1).last==logical && p.count(k)==1)
		let bytes=try Data(contentsOf:first), inode=try fm.attributesOfItem(atPath:first.path)[.systemFileNumber] as! NSNumber
		// Explicit export while a read lease is alive. A writable user inode can
		// never alias the source; overwriting it must leave the served bytes intact.
		let aborted=Flag()
		do {
			_ = try t[2].export { dir,exclusive in
				try SharedSnapshotIPA.export(folder:dir,documents:docs,name:"cancelled.ipa",exclusive:exclusive,
					cancelled:{aborted.cancelled},progress:{_,_ in aborted.cancel()})
			}
			preconditionFailure("published a cancelled export")
		} catch is CancellationError {}
		precondition(!fm.fileExists(atPath:docs.appendingPathComponent("Archives/cancelled.ipa").path))
		precondition((try? fm.contentsOfDirectory(atPath:first.deletingLastPathComponent().path))==["Package.ipa"])
		let exported=try t[2].export { dir,exclusive in
			precondition(!exclusive);return try SharedSnapshotIPA.export(folder:dir,documents:docs,name:"user.ipa",exclusive:exclusive,cancelled:{false},progress:{p.progress(99,$0,$1)})
		}
		precondition(p.counts(99).first==0 && p.counts(99).last==Int64(bytes.count))
		let initial=try Data(contentsOf:exported),copiedInode=try fm.attributesOfItem(atPath:exported.path)[.systemFileNumber] as! NSNumber
		precondition(initial==bytes && inode != copiedInode)
		try Data("modified by export owner".utf8).write(to:exported)
		do {
			_ = try t[2].export { dir,exclusive in
				try SharedSnapshotIPA.export(folder:dir,documents:docs,name:"user.ipa",exclusive:exclusive,cancelled:{false})
			}
			preconditionFailure("overwrote a Files item")
		} catch let e as NSError { precondition(e.code == Int(EEXIST)) }
		let userBytes=try Data(contentsOf:exported);precondition(userBytes==Data("modified by export owner".utf8))
		let still=try Data(contentsOf:first);precondition(still==bytes)
		let notPublic=base.appendingPathComponent("outside");try fm.createDirectory(at:notPublic,withIntermediateDirectories:false)
		let badDocs=base.appendingPathComponent("alternate");try fm.createDirectory(at:badDocs,withIntermediateDirectories:false)
		try fm.createSymbolicLink(at:badDocs.appendingPathComponent("Archives"),withDestinationURL:notPublic)
		do {_ = try SharedSnapshotIPA.export(folder:first.deletingLastPathComponent(),documents:badDocs,name:"no.ipa",exclusive:false,cancelled:{false});preconditionFailure("followed external Archives link")}catch{}
		precondition((try? fm.contentsOfDirectory(atPath:notPublic.path))==[])
		for i in 0..<n-1 {t[i].release()}
		precondition(fm.fileExists(atPath:first.path))
		let moved=try t[n-1].export { dir,exclusive in
			precondition(exclusive);return try SharedSnapshotIPA.export(folder:dir,documents:docs,name:"sole.ipa",exclusive:exclusive,cancelled:{false})
		}
		let movedInode=try fm.attributesOfItem(atPath:moved.path)[.systemFileNumber] as! NSNumber
		precondition(movedInode==inode && !fm.fileExists(atPath:first.path));t[n-1].release()
		let after=try fm.contentsOfDirectory(atPath:work.path);precondition(after.isEmpty)
		let seconds=ProcessInfo.processInfo.systemUptime-tick
		print("PASS N=12 simultaneous reservations, 2 cancellations, one \(bytes.count)-byte private ZIP; independent export + sole move in \(String(format:"%.3f",seconds)) s")
		// Distinct compression, signing row, immutable UUID and generation must
		// not coalesce. Wrong-generation replay fails at FINAL publication.
		let variants=[k,SnapshotIPAKey(version:v,generation:seal,compression:1,signedRow:false),
			SnapshotIPAKey(version:v,generation:seal,compression:0,signedRow:true),
			SnapshotIPAKey(version:v2,generation:seal2,compression:0,signedRow:false)]
		let ts=variants.map(pool.reserve)
		let separate=ts.map { ticket in Task {try await ticket.package(progress:{_,_ in},cancelled:{false})} }
		var paths=Set<URL>()
		for j in separate {paths.insert(try await j.value)};precondition(paths.count==variants.count)
		for ticket in ts {ticket.release()}
		precondition((try? fm.contentsOfDirectory(atPath:work.path))==[])
		let stale=SnapshotIPAKey(version:v,generation:seal2,compression:0,signedRow:false)
		precondition(seal != seal2)
		for _ in 0..<2 {
			let a=pool.reserve(stale),b=pool.reserve(stale)
			do {_ = try await a.package(progress:{_,_ in},cancelled:{false});preconditionFailure("accepted stale seal")}
			catch let e as NSError {precondition(e.code==Int(ESTALE))}
			do {_ = try await b.package(progress:{_,_ in},cancelled:{false});preconditionFailure("reserved old failure lost")}
			catch let e as NSError {precondition(e.code==Int(ESTALE))}
			a.release();b.release();precondition((try? fm.contentsOfDirectory(atPath:work.path))==[])
		}
		precondition(p.count(stale)==2)
		let before=p.count(k)
		let last=pool.reserve(k)
		let interrupted=Task {try await last.package(progress:{_,_ in},cancelled:{false})}
		while p.count(k)==before {try await Task.sleep(nanoseconds:1_000_000)}
		interrupted.cancel()
		do {_ = try await interrupted.value;preconditionFailure("failed cancellation")}catch is CancellationError{}
		last.release()
		for _ in 0..<200 {
			if (try? fm.contentsOfDirectory(atPath:work.path))==[]{break}
			try await Task.sleep(nanoseconds:5_000_000)
		}
		precondition((try? fm.contentsOfDirectory(atPath:work.path))==[])
		let prior=work.appendingPathComponent("FeatherSharedIPA_"+UUID().uuidString)
		try fm.createDirectory(at:prior,withIntermediateDirectories:false)
		let future=Date().addingTimeInterval(2)
		precondition(JobWorkspaceCleaner.sweep(root:work,before:.distantPast,protectedNames:[prior.lastPathComponent],sharedBefore:future)==0)
		precondition(JobWorkspaceCleaner.sweep(root:work,before:.distantPast,sharedBefore:future)==1)
		print("PASS identity isolation, final generation rejection, new retry after failure, last-cancel and crash workspace cleanup")
	}
}
