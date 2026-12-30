// Streaming, read-only provider access; all data movement happens off the UI thread.
import Foundation

enum FeatherArchiveIO {
	typealias ProgressUpdate = @Sendable (Int64, Int64) -> Void
	typealias CancellationCheck = @Sendable () -> Bool

	private final class Transfer: @unchecked Sendable {
		private let lock = NSLock()
		private var stopped = false
		private var lastTime: TimeInterval = -.infinity
		private var lastTotal: UInt64?
		private var lastDone: UInt64?
		let observer: ProgressUpdate
		let externalCancellation: CancellationCheck

		init(_ observer: @escaping ProgressUpdate, _ cancel: @escaping CancellationCheck) {
			self.observer = observer
			self.externalCancellation = cancel
		}

		func cancel() {
			lock.lock()
			stopped = true
			lock.unlock()
		}

		// The transfer serializes callbacks, even with two reader threads. Cancellation can come
		// from a different one. Do not enqueue a main-queue update for every chunk.
		func tick(_ done: UInt64, _ total: UInt64) -> Int32 {
			lock.lock()
			let stop = stopped
			lock.unlock()
			if stop || externalCancellation() { return 1 }
			let now = ProcessInfo.processInfo.systemUptime
			if lastTotal != total || (lastDone != done && (now - lastTime >= 0.12 || done == total)) {
				lastTotal = total
				lastDone = done
				lastTime = now
				observer(Int64(clamping: done), Int64(clamping: total))
			}
			return 0
		}
	}

	private static let callback: FARProgress = { context, done, total in
		guard let context else { return 1 }
		return Unmanaged<Transfer>.fromOpaque(context).takeUnretainedValue().tick(done, total)
	}

	private static func check(_ result: FARResult) throws {
		if result == FAR_OK { return }
		if result == FAR_CANCELLED { throw CancellationError() }
		let message: String
		switch result {
		case FAR_INVALID_ARCHIVE: message = "The ZIP directory is invalid or incomplete."
		case FAR_INVALID_PATH: message = "The archive contains an unsupported or ambiguous path."
		case FAR_UNSUPPORTED: message = "Unsupported split, encrypted, special-file or compression format."
		case FAR_LIMIT: message = "The archive exceeds the configured size or entry budget."
		case FAR_DISK_SPACE: message = "There is not enough free space to finish this transfer."
		case FAR_INTEGRITY: message = "Archive size, CRC or source consistency check failed."
		case FAR_NO_APP: message = "The archive must contain one application and its Info.plist in Payload."
		default: message = "Could not read the source or write to the private staging area."
		}
		throw NSError(domain: "Feather.ArchiveIO", code: Int(result.rawValue),
					  userInfo: [NSLocalizedDescriptionKey: message])
	}

	// Use independent native zlib streams for separate members. Do not
	// attempt to split a single DEFLATE stream or wake a GPU for serial I/O.
	private static var readerWidth: UInt32 {
		let info = ProcessInfo.processInfo
		guard info.activeProcessorCount >= 2 else { return 1 }
		#if canImport(Darwin)
		guard !info.isLowPowerModeEnabled else { return 1 }
		switch info.thermalState {
		case .nominal, .fair: return 2
		default: return 1
		}
		#else
		return 2
		#endif
	}

	private final class ReadAccess: @unchecked Sendable {
		#if canImport(Darwin)
		private let coordinator = NSFileCoordinator(filePresenter: nil)
		func cancel() { coordinator.cancel() }

		func read(_ source: URL, _ body: @escaping @Sendable (URL) -> FARResult) throws -> FARResult {
			let accessed = source.startAccessingSecurityScopedResource()
			defer { if accessed { source.stopAccessingSecurityScopedResource() } }
			var coordinationError: NSError?
			var result = FAR_IO
			// File providers may redirect or materialize the selected URL: keep
			// both its access scope and the coordinated accessor live for all I/O.
			coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { readable in
				result = body(readable)
			}
			if let coordinationError { throw coordinationError }
			return result
		}
		#else
		// Portable tests use ordinary local files; NSFileCoordinator and
		// security-scoped URLs are exercised only in the Apple build.
		func cancel() {}
		func read(_ source: URL, _ body: @escaping @Sendable (URL) -> FARResult) throws -> FARResult {
			body(source)
		}
		#endif
	}

	private static func run(
		_ source: URL, progress: @escaping ProgressUpdate,
		isCancelled: @escaping CancellationCheck,
		operation: @escaping @Sendable (URL, Transfer) -> FARResult
	) async throws {
		let transfer = Transfer(progress, isCancelled)
		let access = ReadAccess()
		try await withTaskCancellationHandler {
			try await Task.detached(priority: .userInitiated) {
				let result = try access.read(source) { readable in
					withExtendedLifetime(transfer) { operation(readable, transfer) }
				}
				try check(result)
			}.value
		} onCancel: {
			transfer.cancel()
			access.cancel()
		}
	}

	static func extractIPA(
		at source: URL, to staging: URL,
		progress: @escaping ProgressUpdate = { _, _ in },
		isCancelled: @escaping CancellationCheck = { false }
	) async throws {
		try await run(source, progress: progress, isCancelled: isCancelled) { readable, transfer in
			readable.withUnsafeFileSystemRepresentation { input in
				staging.withUnsafeFileSystemRepresentation { output in
					FARExtractIPAWithOptions(input, output, 0, 64 * 1024 * 1024,
											readerWidth, nil, callback, Unmanaged.passUnretained(transfer).toOpaque())
				}
			}
		}
	}

	static func writeIPA(
		app: URL, to destination: URL, compression: Int,
		progress: @escaping ProgressUpdate = { _, _ in },
		isCancelled: @escaping CancellationCheck = { false }
	) async throws {
		guard (-1...9).contains(compression) else { try check(FAR_UNSUPPORTED); return }
		try await run(app, progress: progress, isCancelled: isCancelled) { readable, transfer in
			readable.withUnsafeFileSystemRepresentation { input in
				destination.withUnsafeFileSystemRepresentation { output in
					FARWriteIPA(input, output, Int32(compression), 64 * 1024 * 1024,
								callback, Unmanaged.passUnretained(transfer).toOpaque())
				}
			}
		}
	}
}
