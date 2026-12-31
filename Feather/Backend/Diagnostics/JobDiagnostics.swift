import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Only this serial utility queue owns the ring. Synchronous producers enqueue
/// small, typed events; no disk I/O, formatting or sorting on the worker/UI.
final class JobDiagnostics: @unchecked Sendable {
	static let shared = JobDiagnostics()
	static let preference = "Feather.diagnostics.maxBytes"
	private let queue = DispatchQueue(label: "Feather.Diagnostics", qos: .utility)
	private let defaults: UserDefaults?
	private let disk: DiagnosticRing
	private let intake = NSLock()
	private var mailbox: [DiagnosticEvent] = []
	private var mailboxOmissions = 0
	private var draining = false
	private var pending: [DiagnosticEvent] = []
	private var flushScheduled = false
	private var retryAfter: TimeInterval = 0
	private var lost = 0

	init(root: URL? = nil, limit: Int64? = nil, defaults: UserDefaults? = .standard) {
		self.defaults = defaults
		let folder = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
			.appendingPathComponent("FeatherTaskDiagnostics", isDirectory: true)
		self.disk = DiagnosticRing(root: folder, limit: limit ?? Int64(defaults?.integer(forKey: Self.preference) ?? 0))
	}

	func record(_ event: DiagnosticEvent) {
		// A slow Files provider or a full disk must not build an unbounded queue
		// of closures. Prefer retaining a lifecycle edge over a sampled tick.
		intake.lock()
		if mailbox.count >= 256 {
			if event.action != .sample, let i = mailbox.firstIndex(where: { $0.action == .sample }) {
				mailbox.remove(at: i); mailboxOmissions += 1
			} else {
				mailboxOmissions += 1; intake.unlock(); return
			}
		}
		mailbox.append(event)
		if !draining { draining = true; queue.async { self.drain() } }
		intake.unlock()
	}

	private func drain() {
		intake.lock()
		let batch = mailbox, omissions = mailboxOmissions
		mailbox.removeAll(keepingCapacity: true); mailboxOmissions = 0; draining = false
		intake.unlock()
		lost += omissions
		if ProcessInfo.processInfo.systemUptime < retryAfter { lost += batch.count; return }
		pending.append(contentsOf: batch)
		if batch.contains(where: { $0.action != .sample }) || pending.count >= 24 { flush(); return }
		if !flushScheduled {
			flushScheduled = true
			queue.asyncAfter(deadline: .now() + 0.5) { self.flushScheduled = false; self.flush() }
		}
	}

	func flushSoon() { queue.async { self.flush() } }

	private func flush() {
		guard !pending.isEmpty else { return }
		let batch = pending
		pending.removeAll(keepingCapacity: true)
		do { try disk.append(batch); retryAfter = 0 }
		catch {
			// Disk full, protected, or damaged: don't block work or spin allocating
			// indefinitely. Surface the omission explicitly, never journal a raw error.
			lost += batch.count; retryAfter = ProcessInfo.processInfo.systemUptime + 10
		}
	}

	private func read<T>(flushPending: Bool = true, _ body: @escaping () throws -> T) async throws -> T {
		try await withCheckedThrowingContinuation { continuation in
			queue.async {
				if flushPending { self.flush() }
				do { continuation.resume(returning: try body()) }
				catch { continuation.resume(throwing: DiagnosticError.inaccessible) }
			}
		}
	}

	func summary() async -> DiagnosticSummary {
		(await withCheckedContinuation { continuation in
			queue.async {
				if let info = try? self.disk.summary() {
					continuation.resume(returning: DiagnosticSummary(usedBytes: info.usedBytes, limitBytes: info.limitBytes,
						files: info.files, available: self.retryAfter <= ProcessInfo.processInfo.systemUptime, dropped: self.lost))
				} else {
					continuation.resume(returning: DiagnosticSummary(usedBytes: 0, limitBytes: self.disk.limit,
						files: 0, available: false, dropped: self.lost))
				}
			}
		})
	}

	func page(_ filter: DiagnosticFilter, before: DiagnosticCursor? = nil, count: Int = 100) async throws -> [DiagnosticRow] {
		let limit = max(1, min(250, count))
        try Task.checkCancellation()
        let plan = try await read { try self.disk.exportPlan() }
        var result: [DiagnosticRow] = []
        for n in plan.segments.reversed() where before == nil || n <= before!.segment {
            try Task.checkCancellation()
            let remaining = limit - result.count
            result += try await read(flushPending: false) {
                try self.disk.pageChunk(n, plan: plan, filter: filter, before: before, count: remaining)
            }
            if result.count == limit { break }
        }
        return result
	}
	func resize(_ limit: Int64) async throws {
		try await read {
			try self.disk.resize(limit)
			self.defaults?.set(Int(limit), forKey: Self.preference)
		}
	}
	func clear(_ filter: DiagnosticFilter) async throws {
		try await read { try self.disk.clear(filter); self.retryAfter = 0 }
	}
	func export(_ filter: DiagnosticFilter, to folder: URL, includeLocal: Bool = false) async throws -> URL {
		let plan = try await read { try self.disk.exportPlan() }
		let root = disk.root.resolvingSymlinksInPath().standardizedFileURL.path
		// A slow external provider must never monopolize the private writer's
		// queue. Only re-encode one bounded segment at a time. Concurrent
		// retention/erasure invalidates this export rather than sharing a partial.
		return try await Task.detached(priority: .utility) {
			let dir = folder.resolvingSymlinksInPath().standardizedFileURL
			guard dir.path != root, !dir.path.hasPrefix(root + "/") else { throw DiagnosticError.outputConflict }
			let name = "Feather-Diagnostics-" + UUID().uuidString
			let output = dir.appendingPathComponent(name + ".jsonl")
			let temporary = dir.appendingPathComponent("." + name + ".partial")
			let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
			guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
			let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
			do {
				for n in plan.segments {
					let chunk = try await self.read { try self.disk.exportChunk(n, plan: plan, filter: filter, includeLocal: includeLocal) }
					try file.write(contentsOf: chunk)
				}
				try file.synchronize(); try file.close()
				try FileManager.default.moveItem(at: temporary, to: output)
				return output
			} catch {
				try? file.close(); try? FileManager.default.removeItem(at: temporary); throw error
			}
		}.value
	}
}
