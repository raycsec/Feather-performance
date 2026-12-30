import Foundation

/// This is the complete exportable schema. No user-provided String, Error,
/// title, URL, filesystem path, bundle identifier or credential can be stored.
enum DiagnosticAction: String, Codable { case started, phase, sample, ended, restored, recovery, housekeeping }
enum DiagnosticReason: String, Codable {
	case workerFailed, userCancelled, interrupted, relaunch, resumedTransfer, deliveredToSystem
	case finished, cleanupSweep, journalUnavailable, backgroundTimeExpired
	case diskFull, notReadable, notWritable, fileMissing, transportFailure, archiveFailure

	/// Classify only public, fixed domain/code pairs. Do not inspect localized
	/// descriptions, userInfo, underlying errors, file paths or recovery text.
	static func failure(_ error: Error) -> Self {
		let e = error as NSError
		switch (e.domain, e.code) {
		case (NSCocoaErrorDomain, CocoaError.fileWriteOutOfSpace.rawValue): return .diskFull
		case (NSCocoaErrorDomain, CocoaError.fileReadNoPermission.rawValue): return .notReadable
		case (NSCocoaErrorDomain, CocoaError.fileWriteNoPermission.rawValue): return .notWritable
		case (NSCocoaErrorDomain, CocoaError.fileReadNoSuchFile.rawValue): return .fileMissing
		case (NSURLErrorDomain, _): return .transportFailure
		case ("Feather.ArchiveIO", _): return .archiveFailure
		default: return .workerFailed
		}
	}
}
struct DiagnosticEvent: Codable, Identifiable {
	let id: UUID
	let at: Date
	let job: UUID?
	let action: DiagnosticAction
	let kind: JobKind?
	let phase: TaskPhase?
	let status: JobStatus?
	let reason: DiagnosticReason?
	let unit: JobUnit?
	let current: Int64?
	let total: Int64?
	let elapsedSeconds: Double?
	let unitsPerSecond: Double?

	init(_ action: DiagnosticAction, record: JobRecord? = nil, reason: DiagnosticReason? = nil,
		 rate: Double? = nil, itemCount: Int64? = nil, at date: Date = Date()) {
		self.id = UUID(); self.at = date; self.job = record?.id; self.action = action
		self.kind = record?.kind; self.phase = record.flatMap { TaskPhase(rawValue: $0.stage) }
		self.status = record?.status; self.reason = reason; self.unit = record?.unit ?? (itemCount == nil ? nil : .items)
		self.current = record?.current.flatMap { $0 >= 0 ? $0 : nil } ?? itemCount
		self.total = record?.total.flatMap { $0 > 0 ? $0 : nil }
		self.elapsedSeconds = record.map { max(0, date.timeIntervalSince($0.startedAt)) }
		self.unitsPerSecond = rate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
	}

	var isError: Bool { status == .failed || status == .interrupted || reason == .journalUnavailable }
}
struct DiagnosticFilter: Equatable {
	var job: UUID?
	var errorsOnly = false
	func accepts(_ event: DiagnosticEvent) -> Bool {
		(job == nil || event.job == job) && (!errorsOnly || event.isError)
	}
}
struct DiagnosticCursor: Hashable { let segment: Int64; let line: Int }
struct DiagnosticRow: Identifiable {
	let cursor: DiagnosticCursor
	let event: DiagnosticEvent
	var id: UUID { event.id }
}
struct DiagnosticSummary {
	let usedBytes: Int64, limitBytes: Int64
	let files: Int
	let available: Bool
	var dropped: Int = 0
}
