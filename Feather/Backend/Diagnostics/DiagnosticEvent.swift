import Foundation

/// Portable events contain only controlled values. Optional local metadata is removed by default on sharing.
enum DiagnosticAction: String, Codable { case started, phase, sample, ended, restored, recovery, housekeeping, context, queued, admitted, archiveFacts, continuedRequested, continuedGranted, scheduledImportGranted, finiteRuntime, foregroundOnly }
struct DiagnosticEvent: Codable, Identifiable {
	let id: UUID
	let at: Date
	let job: UUID?
	let action: DiagnosticAction
	let kind: JobKind?
    let presentationPurpose:JobPresentationPurpose?
	let phase: TaskPhase?
	let status: JobStatus?
	let reason: DiagnosticReason?
	let unit: JobUnit?
	let current: Int64?
	let total: Int64?
	let elapsedSeconds: Double?
	let unitsPerSecond: Double?
	let archiveReuse:ArchiveReuseFacts?
    let receivedPackageBytes:Int64?
	var local: DiagnosticLocal?

	init(_ action: DiagnosticAction, record: JobRecord? = nil, reason: DiagnosticReason? = nil,
		 rate: Double? = nil, local: DiagnosticLocal? = nil, itemCount: Int64? = nil, at date: Date = Date()) {
		self.archiveReuse = action == .archiveFacts ? record?.archiveReuse:nil
        self.receivedPackageBytes = (action == .ended || action == .restored || record?.stage == TaskPhase.waitingImport.rawValue) && record?.kind == .download ? record?.receivedPackageBytes.flatMap { $0 >= 22 ? $0:nil }:nil
		self.local = local?.isEmpty == false ? local : nil
		self.id = UUID(); self.at = date; self.job = record?.id; self.action = action
		self.presentationPurpose=record.flatMap{$0.presentationPurpose?.normalized(for:$0.kind)}
        self.kind = record?.kind; self.phase = record.flatMap { TaskPhase(rawValue: $0.stage) }
		self.status = record?.status; self.reason = reason; self.unit = record?.unit ?? (itemCount == nil ? nil : .items)
		self.current = record?.current.flatMap { $0 >= 0 ? $0 : nil } ?? itemCount
		self.total = record?.total.flatMap { $0 > 0 ? $0 : nil }
		self.elapsedSeconds = record.map { max(0, date.timeIntervalSince($0.startedAt)) }
		self.unitsPerSecond = rate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
	}

	var isError: Bool { status == .failed || status == .interrupted || reason == .journalUnavailable }
}

// Presentation only: computed from the stored counters, never encoded in exports.
extension DiagnosticEvent {
	var displayMeasurement: String? {
		guard let current, current >= 0 else { return nil }
		let denominator = total.flatMap { $0 > 0 && current <= $0 ? $0 : nil }
		let counts = denominator.map { "\(current.formatted()) / \($0.formatted())" } ?? current.formatted()
		let measured: String
		switch unit {
		case .bytes: measured = TaskWords.format("%@ bytes", counts)
		case .items: measured = TaskWords.format("%@ items", counts)
		default: measured = counts
		}
		guard let denominator else { return unit == .percent ? nil : measured }
		let percent = TaskWords.percent(Double(current) / Double(denominator))
		return unit == .percent ? percent : measured + " · " + percent
	}

	var displayRate: String? {
		guard let speed = unitsPerSecond, speed.isFinite, speed > 0, let unit else { return nil }
		switch unit {
		case .percent:
			guard let total, total > 0 else { return nil }
			return TaskWords.format("%@/s", TaskWords.percent(speed / Double(total)))
		case .items:
			return TaskWords.format("%@ items/s", speed.formatted(.number.precision(.fractionLength(1))))
		case .bytes:
			let n = speed.formatted(.number.precision(.fractionLength(1)))
			return TaskWords.format("%@/s", TaskWords.format("%@ bytes", n))
		}
	}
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

extension DiagnosticAction {
	var title: String {
		switch self {
		case .continuedRequested: return issueText("Continued processing requested; not yet granted.")
		case .continuedGranted: return issueText("Continued processing granted. The system can stop this work.")
		case .scheduledImportGranted: return issueText("Using scheduled system time to import the received file.")
		case .finiteRuntime: return issueText("Only limited background time is available.")
		case .foregroundOnly: return issueText("App processing. No background time is confirmed.")
		case .archiveFacts:return issueText("Archive publication facts")
		case .queued: return issueText("Waiting for capacity")
		case .admitted: return issueText("Resource granted")
		case .started: return issueText("Task started")
		case .phase: return issueText("Stage changed")
		case .sample: return issueText("Progress sample")
		case .ended: return issueText("Task ended")
		case .restored: return issueText("Reattached")
		case .recovery: return issueText("Recovery")
		case .housekeeping: return issueText("Cleanup")
		case .context: return issueText("Task context")
		}
	}
}
