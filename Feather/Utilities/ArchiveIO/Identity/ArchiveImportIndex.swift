// Exact input identities. No source URL, private key, provisioning data, or
// archive content is persisted in this advisory, recoverable receipt index.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct ArchiveFingerprint: Codable, Equatable, Sendable {
	let sha256: String
	let byteCount: UInt64
}

private func archiveHex(_ bytes: [UInt8]) -> String {
	let digits = Array("0123456789abcdef".utf8)
	var out = [UInt8]()
	out.reserveCapacity(bytes.count * 2)
	for byte in bytes { out.append(digits[Int(byte >> 4)]); out.append(digits[Int(byte & 15)]) }
	return String(decoding: out, as: UTF8.self)
}

private func validDigest(_ text: String) -> Bool {
	text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

enum ArchiveIdentityError: Error, LocalizedError {
	case unavailable, changed, invalidReceipt, reservationClosed
	var errorDescription: String? {
		switch self {
		case .unavailable: return "Cannot read the package or its local import index."
		case .changed: return "The selected file changed during import. Please select the current version."
		case .invalidReceipt: return "The saved import identity did not pass its integrity check."
		case .reservationClosed: return "The import reservation is no longer active."
		}
	}
}

struct ArchiveImportReceipt: Codable, Equatable, Sendable {
	let schema: Int
	let original: ArchiveFingerprint
	let versionID: UUID
	let manifestSHA256: String
	let checksum: String

	fileprivate static func make(_ original: ArchiveFingerprint, _ id: UUID, _ manifest: String) throws -> Self {
		guard validDigest(original.sha256), validDigest(manifest) else { throw ArchiveIdentityError.invalidReceipt }
		let payload = Data(("Feather-Original-IPA/v1\n" + original.sha256 + "\n" +
							String(original.byteCount) + "\n" + id.uuidString.lowercased() + "\n" + manifest).utf8)
		var out = [UInt8](repeating: 0, count: 32)
		guard payload.withUnsafeBytes({ FAIDigestBytes($0.baseAddress, UInt32($0.count), &out) == 0 }) else {
			throw ArchiveIdentityError.unavailable
		}
		return Self(schema: 1, original: original, versionID: id, manifestSHA256: manifest, checksum: archiveHex(out))
	}

	fileprivate func valid(for wanted: ArchiveFingerprint) -> Bool {
		schema == 1 && original == wanted && (try? Self.make(wanted, versionID, manifestSHA256)) == self
	}
}

private final class IdentityCancel: @unchecked Sendable {
	private let lock = NSLock()
	private var stopped = false
	let external: @Sendable () -> Bool
	init(_ external: @escaping @Sendable () -> Bool) { self.external = external }
	func stop() { lock.lock(); stopped = true; lock.unlock() }
	var isStopped: Bool {
		lock.lock(); let s = stopped; lock.unlock()
		return s || external()
	}
}

private final class IdentityObserver: @unchecked Sendable {
	let progress: @Sendable (Int64, Int64) -> Void
	let cancelled: @Sendable () -> Bool
	private var previous: UInt64?
	private var last: TimeInterval = -.infinity
	init(progress: @escaping @Sendable (Int64, Int64) -> Void, cancelled: @escaping @Sendable () -> Bool) {
		self.progress = progress; self.cancelled = cancelled
	}
	func tick(_ done: UInt64, _ total: UInt64) -> Int32 {
		// Native hash and ZIP readers serialize callbacks; cancellation is
		// checked on every chunk, not just the coalesced UI updates.
		if cancelled() { return 1 }
		let t = ProcessInfo.processInfo.systemUptime
		if previous == nil || (previous != done && (t-last >= 0.12 || done == total)) {
			previous = done; last = t
			progress(Int64(clamping: done), Int64(clamping: total))
		}
		return 0
	}
}

private let identityTick: FAIProgress = { pointer, done, total in
	guard let pointer else { return 1 }
	return Unmanaged<IdentityObserver>.fromOpaque(pointer).takeUnretainedValue().tick(done,total)
}

final class ArchivePinnedSource: @unchecked Sendable {
	private let lock = NSLock()
	private var file: OpaquePointer?
	fileprivate init(_ url: URL) throws {
		file = try url.withUnsafeFileSystemRepresentation { path in
			guard let p = FAIOpen(path) else {
				let code = errno // capture immediately before releasing the provider URL representation
				throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
			}
			return p
		}
	}
	func borrow<T>(recheck: Bool = true, _ body: (OpaquePointer) throws -> T) throws -> T {
		lock.lock(); defer { lock.unlock() }
		guard let file else { throw ArchiveIdentityError.unavailable }
		guard FAIUnchanged(file) == 1 else { throw ArchiveIdentityError.changed }
		let result = try body(file)
		guard !recheck || FAIUnchanged(file) == 1 else { throw ArchiveIdentityError.changed }
		return result
	}
	fileprivate func check() throws { try borrow { _ in () } }
	fileprivate func invalidate() {
		lock.lock(); defer { lock.unlock() }
		if let file { FAIClose(file); self.file = nil }
	}
	deinit { invalidate() }

	fileprivate func fingerprint(_ observer: IdentityObserver) async throws -> ArchiveFingerprint {
		try await Task.detached(priority: .utility) { [self] in
			try borrow { file in
				var bytes = [UInt8](repeating: 0,count:32), count: UInt64 = 0
				let r = withExtendedLifetime(observer) {
					FAIFingerprint(file,&bytes,&count,FeatherMemoryBudget.current().chunkBytes,
								   identityTick,Unmanaged.passUnretained(observer).toOpaque())
				}
				if r == 2 { throw CancellationError() }
				if r == 3 { throw ArchiveIdentityError.changed }
				guard r == 0 else { throw ArchiveIdentityError.unavailable }
				return ArchiveFingerprint(sha256: archiveHex(bytes), byteCount: count)
			}
		}.value
	}

	func extract(to staging: URL, progress: @escaping @Sendable (Int64, Int64) -> Void,
				 isCancelled: @escaping @Sendable () -> Bool) async throws {
		let stop = IdentityCancel(isCancelled)
		try await withTaskCancellationHandler {
			try await Task.detached(priority: .userInitiated) { [self] in
				try borrow { file in
					let observer = IdentityObserver(progress:progress,cancelled:{stop.isStopped})
					let budget = FeatherMemoryBudget.current(.stagingExtraction)
					let r = withExtendedLifetime(observer) {
						staging.withUnsafeFileSystemRepresentation { dst in
							FARExtractPinnedAdaptive(FAIDescriptor(file),dst,64 * 1024 * 1024,budget.workers,budget.chunkBytes,
								{ FeatherMemoryBudget.current(.stagingExtraction).workers }, nil, identityTick,Unmanaged.passUnretained(observer).toOpaque())
						}
					}
					try FeatherArchiveIO.check(r)
				}
			}.value
		} onCancel: { stop.stop() }
	}
}

private final class IdentityResultBox<T>: @unchecked Sendable {
	private let gate = DispatchSemaphore(value: 0)
	private let lock = NSLock()
	private var value: Result<T,Error>?
	func send(_ result: Result<T,Error>) { lock.lock(); value = result; lock.unlock(); gate.signal() }
	func wait() throws -> T {
		gate.wait(); lock.lock(); let result = value; value = nil; lock.unlock()
		guard let result else { throw ArchiveIdentityError.unavailable }
		return try result.get()
	}
}

final class IdentityFileAccess: @unchecked Sendable {
	#if canImport(Darwin)
	let coordinator = NSFileCoordinator(filePresenter:nil)
	func cancel() { coordinator.cancel() }
	#else
	func cancel() {}
	#endif

	func withPinned<T: Sendable>(source: URL, operation: @escaping @Sendable (ArchivePinnedSource) async throws -> T) async throws -> T {
		#if canImport(Darwin)
		// No Swift actor or cooperative-executor thread is blocked. A bounded
		// caller-owned I/O slot holds this private GCD accessor; the async work
		// is free to visit MainActor/DB/CAS, and must not reacquire that I/O slot.
		return try await withCheckedThrowingContinuation { continuation in
			DispatchQueue.global(qos:.utility).async { [self] in
				let scoped = source.startAccessingSecurityScopedResource()
				defer { if scoped { source.stopAccessingSecurityScopedResource() } }
				var coordinationError: NSError?
				var outcome: Result<T,Error>?
				coordinator.coordinate(readingItemAt: source, options:.withoutChanges,error:&coordinationError) { readable in
					outcome = Result {
						let pinned = try ArchivePinnedSource(readable)
						defer { pinned.invalidate() }
						let box = IdentityResultBox<T>()
						Task.detached(priority:.utility) {
							do { box.send(.success(try await operation(pinned))) } catch { box.send(.failure(error)) }
						}
						let result = try box.wait()
						try pinned.check()
						return result
					}
				}
				if let coordinationError { continuation.resume(throwing:coordinationError) }
				else if let outcome { continuation.resume(with:outcome) }
				else { continuation.resume(throwing:ArchiveIdentityError.unavailable) }
			}
		}
		#else
		let pinned = try ArchivePinnedSource(source)
		defer { pinned.invalidate() }
		let result = try await operation(pinned)
		try pinned.check()
		return result
		#endif
	}
}

final class ArchiveImportReservation: @unchecked Sendable {
	let fingerprint: ArchiveFingerprint
	private let recordURL: URL
	private let mutex = NSLock()
	private var fd: Int32
	fileprivate init(_ fingerprint: ArchiveFingerprint, _ record: URL, _ fd: Int32) {
		self.fingerprint = fingerprint; self.recordURL = record; self.fd = fd
	}
	/* Call ONLY after projection, immutable snapshot and database row are
	   durable. A failed receipt write loses an optimization, not stored app
	   content. The owner always closes the reservation, success or failure. */
	func publish(versionID: UUID, manifestSHA256: String) throws {
		mutex.lock(); defer { mutex.unlock() }
		guard fd >= 0 else { throw ArchiveIdentityError.reservationClosed }
		let record = try ArchiveImportReceipt.make(fingerprint, versionID, manifestSHA256)
		let encoded = try JSONEncoder().encode(record)
		try encoded.write(to:recordURL,options:.atomic)
		// One successful durable-commit receipt per owner. Never let a reused
		// reservation replace it with another library version.
		FAIUnlock(fd); fd = -1
	}
	func close() {
		mutex.lock(); defer { mutex.unlock() }
		if fd >= 0 { FAIUnlock(fd); fd = -1 }
	}
	deinit { close() }
}

enum ArchiveImportDecision: Sendable {
	case reused(ArchiveImportReceipt)
	case extracted(ArchiveImportReservation)
}

final class ArchiveImportIndex: @unchecked Sendable {
	static let shared = ArchiveImportIndex()
	private let root: URL?
	init(root: URL? = nil) { self.root = root }

	private func folders() throws -> (records:URL,locks:URL) {
		let fm = FileManager.default
		let dir: URL
		if let root { dir = root }
		else {
			guard let base = fm.urls(for:.applicationSupportDirectory,in:.userDomainMask).first else {
				throw ArchiveIdentityError.unavailable
			}
			dir = base.appendingPathComponent("FeatherOriginalImportIndex-v1",isDirectory:true)
		}
		let records = dir.appendingPathComponent("records",isDirectory:true), locks = dir.appendingPathComponent("locks",isDirectory:true)
		for url in [dir,records,locks] {
			try fm.createDirectory(at:url,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
			let values = try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
			guard values.isDirectory == true,values.isSymbolicLink != true else { throw ArchiveIdentityError.unavailable }
		}
		return (records,locks)
	}

	private func receipt(at url: URL, for fingerprint: ArchiveFingerprint) -> ArchiveImportReceipt? {
		let fd = url.path.withCString { open($0,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK) }
		guard fd >= 0 else { return nil }
		let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
		defer { try? handle.close() }
		var statbuf = stat()
		guard fstat(fd,&statbuf)==0, (statbuf.st_mode & S_IFMT) == S_IFREG,
			  statbuf.st_size > 0, statbuf.st_size <= 4096,
			  let data = try? handle.read(upToCount:4097), data.count == Int(statbuf.st_size),
			  let receipt = try? JSONDecoder().decode(ArchiveImportReceipt.self,from:data),
			  receipt.valid(for:fingerprint) else { return nil }
		return receipt
	}

	func resolve(
		source: URL, hashProgress: @escaping @Sendable (Int64,Int64) -> Void,
		isCancelled: @escaping @Sendable () -> Bool,
		validate: @escaping @Sendable (ArchiveImportReceipt) async throws -> Bool,
		extract: @escaping @Sendable (ArchivePinnedSource) async throws -> Void
	) async throws -> ArchiveImportDecision {
		let access = IdentityFileAccess(), stop = IdentityCancel(isCancelled)
		return try await withTaskCancellationHandler {
			try await access.withPinned(source:source) { [self] pinned in
				guard !stop.isStopped else { throw CancellationError() }
				let key = try await pinned.fingerprint(IdentityObserver(progress:hashProgress,cancelled:{stop.isStopped}))
				let dirs = try folders()
				let recordURL = dirs.records.appendingPathComponent(key.sha256 + "-" + String(key.byteCount) + ".json")
				// Fixed permanent lock shards: removing/recreating a held lock
				// file would allow two owners for the same identity. No stale
				// pid files or unbounded per-file lock entries are needed.
				let lock = dirs.locks.appendingPathComponent(String(key.sha256.prefix(2)) + ".lock")
				var fd: Int32
				repeat {
					guard !stop.isStopped else { throw CancellationError() }
					fd = lock.path.withCString { FAITryLock($0) }
					if fd == -2 { try await Task.sleep(nanoseconds:60_000_000) }
				} while fd == -2
				guard fd >= 0 else { throw ArchiveIdentityError.unavailable }
				let lease = ArchiveImportReservation(key,recordURL,fd)
				do {
					if let candidate = receipt(at:recordURL,for:key) {
						let live: Bool
						do { live = try await validate(candidate) }
						catch is CancellationError { throw CancellationError() }
						catch { live = false }
						guard !stop.isStopped else { throw CancellationError() }
						if live { try pinned.check(); lease.close(); return .reused(candidate) }
					}
					guard !stop.isStopped else { throw CancellationError() }
					try pinned.check()
					try await extract(pinned)
					guard !stop.isStopped else { throw CancellationError() }
					try pinned.check()
					return .extracted(lease)
				} catch {
					lease.close(); throw error
				}
			}
		} onCancel: { stop.stop(); access.cancel() }
	}
}
