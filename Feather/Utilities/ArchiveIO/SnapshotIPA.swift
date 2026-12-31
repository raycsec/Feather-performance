// The normal install/export path consumes the immutable CAS stream; no full
// .app clone or materialization is needed. Only the requested IPA is created.
import Foundation

enum SnapshotIPA {
	typealias Progress = @Sendable (Int64, Int64) -> Void
	typealias Check = @Sendable () -> Bool

	private final class Transfer: @unchecked Sendable {
		let check: Check
		let progress: Progress
		let lock = NSLock()
		var cancelled = false
		// The subscriber is invoked serially by the synchronous snapshot reader.
		var lastReport = -Double.infinity
		var lastTotal: Int64 = -1
		init(_ check: @escaping Check, _ progress: @escaping Progress) {
			self.check = check; self.progress = progress
		}
		func stop() { lock.lock(); cancelled = true; lock.unlock() }
		func shouldStop() -> Bool {
			lock.lock(); let flag = cancelled; lock.unlock()
			return flag || check()
		}
		func update(_ done: Int64, _ total: Int64) {
			let now = ProcessInfo.processInfo.systemUptime
			if total != lastTotal || now - lastReport >= 0.25 || (total > 0 && done == total) {
				lastTotal = total; lastReport = now; progress(done, total)
			}
		}
	}

	// Pool identity only, never a successful integrity/installation check. The
	// full replay must return this exact digest before any shared output exists.
	static func generation(store: URL, version: UUID, cancelled: @escaping Check) async throws -> String {
		let probe = Transfer(cancelled, { _,_ in })
		let reader = Task.detached(priority: .utility) { () throws -> String in
			if probe.shouldStop() { throw CancellationError() }
			var digest = [CChar](repeating: 0, count: 65)
			let rc = withExtendedLifetime(probe) {
				fs_snapshot_generation(store.path, version.uuidString.lowercased(), &digest, { raw in
					guard let raw else { return 1 }
					return Unmanaged<Transfer>.fromOpaque(raw).takeUnretainedValue().shouldStop() ? 1 : 0
				}, Unmanaged.passUnretained(probe).toOpaque())
			}
			if rc == ECANCELED { throw CancellationError() }
			guard rc == 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(rc)) }
			return String(cString: digest)
		}
		return try await withTaskCancellationHandler(operation: { try await reader.value }, onCancel: { probe.stop() })
	}

	static func write(version: UUID, to output: URL, compression: Int,
		progress: @escaping Progress = { _, _ in }, isCancelled: @escaping Check = { false }) async throws {
		let store = BundleSnapshots.shared.root
		try await write(store: store, version: version, to: output, compression: compression,
			progress: progress, isCancelled: isCancelled)
	}

	static func write(store: URL, version: UUID, generation: String? = nil, to output: URL, compression: Int,
		progress: @escaping Progress, isCancelled: @escaping Check) async throws {
		guard (-2...9).contains(compression), store.isFileURL, output.isFileURL else {
			throw NSError(domain: "Feather.SnapshotIPA", code: Int(EINVAL))
		}
		let transfer = Transfer(isCancelled, progress)
		let id = version.uuidString.lowercased()
		try await withTaskCancellationHandler {
			try await Task.detached(priority: .userInitiated) {
				let status: Int32 = withExtendedLifetime(transfer) {
					let cap = FeatherMemoryBudget.current(.snapshotEncoding).workers
					let context = Unmanaged.passUnretained(transfer).toOpaque()
					var lease: OpaquePointer?, granted: UInt32 = 0
					let admission = FARAcquireCodecBudget(compression == -2 ? cap : 1, cap,
						{ FeatherMemoryBudget.current(.snapshotEncoding).workers }, { raw, _, _ in
							guard let raw else { return 1 }
							return Unmanaged<Transfer>.fromOpaque(raw).takeUnretainedValue().shouldStop() ? 1 : 0
						}, context, &lease, &granted)
					guard admission == 0 else { return admission }
					defer { FARReleaseCodecBudget(lease) }
					return store.withUnsafeFileSystemRepresentation { source in
						output.withUnsafeFileSystemRepresentation { dest in
							FARWriteSnapshotIPAWithWorkers(source, id, generation, dest, Int32(compression), 64 << 20, granted, { raw in
								guard let raw else { return 1 }
								return Unmanaged<Transfer>.fromOpaque(raw).takeUnretainedValue().shouldStop() ? 1 : 0
							}, { raw, done, total in
								guard let raw else { return }
								Unmanaged<Transfer>.fromOpaque(raw).takeUnretainedValue().update(done, total)
							}, Unmanaged.passUnretained(transfer).toOpaque())
						}
					}
				}
				guard status != 0 else { return }
				if status == ECANCELED { throw CancellationError() }
				let reason: String
				switch status {
				case ENOSPC, EDQUOT: reason = "Not enough free space to create the IPA."
				case EBADMSG: reason = "Snapshot verification failed. No IPA was published."
				case EEXIST: reason = "An IPA already exists at the destination."
				default: reason = "Could not create an IPA from the snapshot."
				}
				throw NSError(domain: "Feather.SnapshotIPA", code: Int(status),
					userInfo: [NSLocalizedDescriptionKey: reason])
			}.value
		} onCancel: { transfer.stop() }
	}
}
