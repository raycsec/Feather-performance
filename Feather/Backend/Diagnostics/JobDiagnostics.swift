import Foundation

/// Only this serial utility queue owns the ring. Synchronous producers enqueue
/// small, typed events; no disk I/O, formatting or sorting on the worker/UI.
final class JobDiagnostics: @unchecked Sendable {
	static let shared = JobDiagnostics()
	static let preference = "Feather.diagnostics.maxBytes"
	private let queue = DispatchQueue(label: "Feather.Diagnostics", qos: .utility)
	private let defaults: UserDefaults?
	private let disk: DiagnosticRing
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
		queue.async {
			if ProcessInfo.processInfo.systemUptime < self.retryAfter { self.lost += 1; return }
			self.pending.append(event)
			// Critical edges aren't delayed by the progress batch timer.
			if event.action != .sample || self.pending.count >= 24 { self.flush(); return }
			if !self.flushScheduled {
				self.flushScheduled = true
				self.queue.asyncAfter(deadline: .now() + 0.5) {
					self.flushScheduled = false
					self.flush()
				}
			}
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

	private func read<T>(_ body: @escaping () throws -> T) async throws -> T {
		try await withCheckedThrowingContinuation { continuation in
			queue.async {
				self.flush()
				do { continuation.resume(returning: try body()) }
				catch { continuation.resume(throwing: DiagnosticError.inaccessible) }
			}
		}
	}

	func summary() async -> DiagnosticSummary {
		(await withCheckedContinuation { continuation in
			queue.async {
				self.flush()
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
		try await read { try self.disk.page(filter, before: before, count: count) }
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
	func export(_ filter: DiagnosticFilter, to folder: URL) async throws -> URL {
		try await read { try self.disk.export(filter, to: folder) }
	}
}
