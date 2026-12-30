// Ephemeral single-flight. A ready package is kept only while a specific caller
// owns a reservation (including queued requests / active system range retries).
import Foundation

struct SnapshotIPAKey: Hashable, Sendable {
	let version: UUID
	let generation: String
	let compression: Int
	let signedRow: Bool
	// Snapshot seal covers bytes, executable mode, links, timestamps, signatures
	// and xattrs. This revision distinguishes ZIP policy independent of the seal.
	let writerRevision = 1
}

final class SharedSnapshotIPA: @unchecked Sendable {
	typealias Progress = @Sendable (Int64, Int64) -> Void
	typealias Stop = @Sendable () -> Bool
	typealias Build = @Sendable (SnapshotIPAKey, URL, @escaping Progress, @escaping Stop) async throws -> Void
	private let root: URL, build: Build
	private let lock = NSLock()
	private var active = [SnapshotIPAKey: Group]()

	init(root: URL, build: @escaping Build) { self.root = root; self.build = build }
	fileprivate final class Pulse: @unchecked Sendable {
		private let lock = NSLock(), callback: Progress
		private var done: Int64 = -1, total: Int64 = -1
		init(_ callback: @escaping Progress) { self.callback = callback }
		func offer(_ value: (Int64,Int64)) {
			// Serializes just this subscriber, never under the pool lock. An
			// initial replay racing a newer producer sample cannot go backwards.
			lock.lock(); defer { lock.unlock() }
			guard value.0 >= done, value.1 >= total, value.0 != done || value.1 != total else { return }
			(done,total) = value; callback(done,total)
		}
	}
	fileprivate final class Slot {
		var waiter: CheckedContinuation<URL,Error>?
		var pulse: Pulse?
	}
	fileprivate final class Group: @unchecked Sendable {
		let key: SnapshotIPAKey, folder: URL, file: URL, protection: WorkspaceUseLease
		var members = [UUID:Slot](), started = false, finished = false, owns = false, consumed = false
		var error: Error?, latest: (Int64,Int64)?
		init(_ key: SnapshotIPAKey, root: URL) {
			self.key = key
			let name = "FeatherSharedIPA_" + UUID().uuidString
			protection = WorkspaceUseLease(name)
			folder = root.appendingPathComponent(name, isDirectory:true)
			file = folder.appendingPathComponent("Package.ipa")
		}
	}
	final class Ticket: @unchecked Sendable {
		fileprivate let pool: SharedSnapshotIPA, group: Group, id = UUID()
		fileprivate init(_ pool: SharedSnapshotIPA, _ group: Group) { self.pool=pool; self.group=group }
		deinit { release() }
		func release() { pool.drop(group,id) }
		func package(progress:@escaping Progress,cancelled:@escaping Stop) async throws -> URL {
			if Task.isCancelled || cancelled() { release(); throw CancellationError() }
			// External JobCenter cancellation is not necessarily Swift task cancellation.
			// One cheap sleeping watchdog per waiting request; none after handoff.
			let watch = Task.detached(priority:.utility) { [pool,group,id] in
				while !Task.isCancelled {
					if cancelled() { pool.drop(group,id); return }
					do { try await Task.sleep(nanoseconds:80_000_000) } catch { return }
				}
			}
			defer { watch.cancel() }
			let result: URL = try await withTaskCancellationHandler(operation: {
				try await withCheckedThrowingContinuation { continuation in
					pool.join(group,id,pulse:Pulse(progress),continuation)
				}
			}, onCancel: { [pool,group,id] in pool.drop(group,id) })
			if Task.isCancelled || cancelled() { release(); throw CancellationError() }
			return result
		}

		// Hold an independent short lease across file I/O. A sole consumer
		// detaches the group before moving: no later request can read that inode.
		func export(_ body: (URL,Bool) throws -> URL) throws -> URL {
			let (temporary,exclusive) = try pool.exportUse(group,id)
			defer { pool.drop(group,temporary) }
			return try body(group.folder,exclusive)
		}
	}
	func reserve(_ key: SnapshotIPAKey) -> Ticket {
		lock.lock(); defer { lock.unlock() }
		let g = active[key] ?? Group(key,root:root); active[key] = g
		let t = Ticket(self,g); g.members[t.id] = Slot()
		return t
	}
	private func exportUse(_ g: Group,_ id: UUID) throws -> (UUID,Bool) {
		lock.lock(); defer { lock.unlock() }
		guard g.members[id] != nil, g.finished, g.error == nil, !g.consumed else { throw CancellationError() }
		let exclusive = g.members.count == 1
		if exclusive { g.consumed = true; if active[g.key] === g { active[g.key] = nil } }
		let extra=UUID();g.members[extra]=Slot()
		return (extra,exclusive)
	}
	private func drop(_ g: Group,_ id: UUID) {
		lock.lock()
		guard let slot = g.members.removeValue(forKey:id) else { lock.unlock(); return }
		let waiter = slot.waiter; slot.waiter = nil
		let empty = g.members.isEmpty
		if empty && active[g.key] === g { active[g.key] = nil }
		let cleanup = empty && (!g.started || g.finished)
		lock.unlock()
		waiter?.resume(throwing:CancellationError())
		if cleanup { clean(g) }
	}
	private func clean(_ g: Group) {
		// owns is set once by the sole writer before finish; never erase an
		// already-existing directory on a creation collision.
		if g.owns { try? FileManager.default.removeItem(at:g.folder) }
		g.protection.release()
	}
	private func abandoned(_ g:Group) -> Bool {
		lock.lock(); defer { lock.unlock() }; return g.members.isEmpty
	}
	private func report(_ g:Group,_ d:Int64,_ t:Int64) {
		guard d >= 0, t >= d else { return }
		lock.lock(); g.latest=(d,t); let pulses = g.members.values.compactMap(\.pulse); lock.unlock()
		pulses.forEach { $0.offer((d,t)) }
	}
	private func join(_ g: Group,_ id: UUID,pulse:Pulse,_ c:CheckedContinuation<URL,Error>) {
		lock.lock()
		guard let member=g.members[id], member.pulse==nil, !g.consumed else {
			lock.unlock(); c.resume(throwing:CancellationError()); return
		}
		member.pulse = pulse
		let latest=g.latest,done=g.finished,error=g.error,start = !g.started && !done
		if !done { member.waiter = c }
		if start { g.started=true }
		lock.unlock()
		if let latest { pulse.offer(latest) }
		if done { if let error { c.resume(throwing:error) } else { c.resume(returning:g.file) };return }
		if start {
			Task.detached(priority:.userInitiated) { [self] in
				do {
					if abandoned(g) { throw CancellationError() }
					try FileManager.default.createDirectory(at:g.folder,withIntermediateDirectories:false,
						attributes:[.posixPermissions:0o700])
					g.owns=true
					try await build(g.key,g.file,{ [self] in report(g,$0,$1) },{ [self] in abandoned(g) })
					try FileManager.default.setAttributes([.posixPermissions:0o400],ofItemAtPath:g.file.path)
					finish(g,error:nil)
				} catch { finish(g,error:error) }
			}
		}
	}
	private func finish(_ g:Group,error:Error?) {
		lock.lock(); g.finished=true; g.error=error
		let waiters=g.members.values.compactMap { s -> CheckedContinuation<URL,Error>? in
			defer { s.waiter=nil }; return s.waiter
		}
		let remove = error != nil || g.members.isEmpty
		if remove && active[g.key] === g { active[g.key]=nil }
		// Failed entries can still have reserved members awaiting scheduler
		// admission. Those tickets retain only the error, not any workspace.
		let deleteNow=g.owns && remove
		if deleteNow { g.owns=false }
		lock.unlock()
		if deleteNow { try? FileManager.default.removeItem(at:g.folder) }
		if remove { g.protection.release() }
		for w in waiters { if let error { w.resume(throwing:error) } else { w.resume(returning:g.file) } }
	}
}

extension SharedSnapshotIPA {
	// App integration supplies only the private workspace and the fixed
	// Documents anchor. The final Files item is NEVER used as a pooled source.
	private final class Cancellation {
		let check: Stop, report: Progress
		var last = -Double.infinity // synchronous export worker callbacks only
		init(_ check: @escaping Stop,_ report:@escaping Progress) { self.check=check;self.report=report }
		func update(_ n:Int64,_ t:Int64) {
			let now=ProcessInfo.processInfo.systemUptime
			if n == t || now-last>=0.25 { last=now;report(n,t) }
		}
	}
	static func export(folder:URL,documents:URL,name:String,exclusive:Bool,cancelled:@escaping Stop,
		progress:@escaping Progress = { _,_ in }) throws -> URL {
		let probe=Cancellation(cancelled,progress)
		let rc=withExtendedLifetime(probe) {
			FARExportPrivateIPA(folder.path,documents.path,name,exclusive ? 1 : 0,{ ptr in
				guard let ptr else { return 1 }
				return Unmanaged<Cancellation>.fromOpaque(ptr).takeUnretainedValue().check() ? 1 : 0
			}, { ptr,n,t in
				guard let ptr else { return }; Unmanaged<Cancellation>.fromOpaque(ptr).takeUnretainedValue().update(n,t)
			},Unmanaged.passUnretained(probe).toOpaque())
		}
		if rc==ECANCELED { throw CancellationError() }
		guard rc==0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(rc)) }
		return documents.appendingPathComponent("Archives",isDirectory:true).appendingPathComponent(name)
	}
}
