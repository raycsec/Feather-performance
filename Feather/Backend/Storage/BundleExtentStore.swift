// Best-effort, byte-verified COW sharing across independently writable bundles.
// There is no canonical file, persistent cache, reference table, or migration.
import Foundation
#if canImport(OSLog)
import OSLog
#endif

enum BundleExtentStore {
	/// Only call after extraction/signing has finished, before publishing the
	/// job's private stage. The staged tree must have no other writers.
	static func compact(stagedTree: URL, matching: URL?,
	                    isCancelled: @escaping @Sendable () -> Bool = { false },
	                    progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws {
		try Task.checkCancellation()
		let stop = CancellationProbe(isCancelled, progress: progress)
		let task = Task.detached(priority: .utility) {
			try run(stagedTree: stagedTree, matching: matching, stop: stop)
		}
		try await withTaskCancellationHandler(operation: {
			try await task.value
		}, onCancel: { stop.cancel(); task.cancel() })
		try Task.checkCancellation()
	}

	private static func isDirectory(_ url: URL) -> Bool {
		guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
		else { return false }
		return values.isDirectory == true && values.isSymbolicLink == false
	}

	private final class CancellationProbe: @unchecked Sendable {
		let check: @Sendable () -> Bool
		let progress: @Sendable (Int64, Int64) -> Void
		private let lock = NSLock()
		private var flag = false
		init(_ check: @escaping @Sendable () -> Bool, progress: @escaping @Sendable (Int64, Int64) -> Void) {
			self.check = check
			self.progress = progress
		}
		func cancel() { lock.lock(); flag = true; lock.unlock() }
		var stopped: Bool {
			lock.lock(); let cancelled = flag; lock.unlock()
			return cancelled || check()
		}
	}

	private static func run(stagedTree: URL, matching: URL?, stop: CancellationProbe) throws {
		let fm = FileManager.default
		let tmp = fm.temporaryDirectory.standardizedFileURL
		let stage = stagedTree.standardizedFileURL
		let parent = stage.deletingLastPathComponent()
		let isPayload = stage.lastPathComponent == "Payload"
		let isImport = isPayload || parent.lastPathComponent == "Payload"
		let work = !isPayload && isImport ? parent.deletingLastPathComponent() : parent
		let workName = work.lastPathComponent
		let prefix = isImport ? "FeatherImport_" : "FeatherSigning_"
		guard work.deletingLastPathComponent().path == tmp.path, workName.hasPrefix(prefix),
		      UUID(uuidString: String(workName.dropFirst(prefix.count))) != nil,
		      isDirectory(work), (!isImport || isDirectory(work.appendingPathComponent("Payload"))),
		      isDirectory(stage) else { return }

		let apps: [URL]
		if isPayload {
			apps = (try? fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)) ?? []
		} else {
			apps = [stage]
		}
		for app in apps where app.pathExtension.lowercased() == "app" && isDirectory(app) {
			if stop.stopped { throw CancellationError() }
			guard let prior = candidate(for: app, preferred: matching, manager: fm) else { continue }
			let uuidDirectory = prior.deletingLastPathComponent()
			let bucket = uuidDirectory.deletingLastPathComponent()
			let candidatePath = [bucket.lastPathComponent, uuidDirectory.lastPathComponent,
			                     prior.lastPathComponent].joined(separator: "/")
			var stats = FeatherExtentStats()
			let rc = withExtendedLifetime(stop) { feather_compact_bundle(tmp.path, workName,
				isImport ? "Payload/" + app.lastPathComponent : app.lastPathComponent,
				bucket.deletingLastPathComponent().path, candidatePath,
				".extent-" + UUID().uuidString, { pointer in
					guard let pointer else { return 1 }
					return Unmanaged<CancellationProbe>.fromOpaque(pointer).takeUnretainedValue().stopped ? 1 : 0
				}, { pointer, processed, total in
					guard let pointer else { return }
					Unmanaged<CancellationProbe>.fromOpaque(pointer).takeUnretainedValue().progress(processed, total)
				}, Unmanaged.passUnretained(stop).toOpaque(), &stats) }
			guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
			if stop.stopped { throw CancellationError() }
			#if canImport(OSLog)
			Logger(subsystem: "Feather", category: "Storage").debug("Bundle compaction: \(stats.files_cloned) files, \(stats.logical_bytes_cloned) logical bytes cloned; \(stats.compared_bytes) logical bytes compared; \(stats.same_clone_family) already related")
			#endif
		}
	}

	/// One known base for signing, or one recent same-named bundle for imports.
	/// No whole-library hashing and no O(versions × bundle bytes) rescans.
	/// The filename is only a lookup hint; it never authorizes replacement.
	private static func candidate(for app: URL, preferred: URL?, manager: FileManager) -> URL? {
		let buckets = [manager.unsigned, manager.signed]
		if let preferred = preferred?.standardizedFileURL {
			let uuid = preferred.deletingLastPathComponent()
			if UUID(uuidString: uuid.lastPathComponent) != nil,
			   buckets.contains(where: { $0.standardizedFileURL.path == uuid.deletingLastPathComponent().path }),
			   isDirectory(uuid.deletingLastPathComponent()), isDirectory(uuid), isDirectory(preferred) {
				return preferred
			}
		}
		let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
		var best: (URL, Date)?
		for bucket in buckets where isDirectory(bucket) {
			guard let dirs = try? manager.contentsOfDirectory(at: bucket,
				includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) else { continue }
			for dir in dirs where UUID(uuidString: dir.lastPathComponent) != nil {
				guard !Task.isCancelled, let attrs = try? dir.resourceValues(forKeys: keys),
				      attrs.isDirectory == true, attrs.isSymbolicLink == false else { continue }
				let date = attrs.contentModificationDate ?? .distantPast
				if let best, best.1 >= date { continue }
				let url = dir.appendingPathComponent(app.lastPathComponent)
				if isDirectory(url) { best = (url, date) }
			}
		}
		return best?.0
	}
}
