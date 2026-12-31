// Pure Foundation state machine shared by the app and the native lifecycle regression tests.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum JobKind: String, Codable, Sendable { case download, importApp, sign, install, export }
// Supplement to the persisted v2 kind. Old readers ignore this optional
// marker; it never authorizes, schedules or retries a different operation.
enum JobPresentationPurpose: String, Codable, Sendable {
    case folderInspection, packagePreparation, unspecified
    // Unknown future display-only hints must not invalidate the entire job
    // journal or authorize a new kind of work. Drop them on the next save.
    init(from decoder:Decoder) throws {
        self = Self(rawValue:try decoder.singleValueContainer().decode(String.self)) ?? .unspecified
    }
    func normalized(for kind:JobKind) -> Self? {
        switch (self,kind) {
        case (.folderInspection,.importApp),(.packagePreparation,.install): return self
        default: return nil
        }
    }
}
extension JobKind {
    func publicOperation(_ purpose:JobPresentationPurpose?) -> TaskOperation {
        switch purpose?.normalized(for:self) {
        case .folderInspection?: return .inspectFolder
        case .packagePreparation?: return .packagePreparation
        case .unspecified?,nil:
            switch self {
            case .download: return .download
            case .importApp: return .importApp
            case .sign: return .sign
            case .install: return .install
            case .export: return .export
            }
        }
    }
}
enum JobStatus: String, Codable, Sendable { case running, succeeded, handedOff, failed, cancelled, interrupted }
// Every entry into the durable import pipeline has an explicit source of execution authority.
enum InboxTrigger: Equatable { case foreground, userResume, scheduled }
enum JobUnit: String, Codable, Sendable { case bytes, items, percent }

/// Verified publication facts, never a network/IO progress sample or an estimate of on-disk size.
struct ArchiveReuseFacts:Codable,Equatable,Sendable {
	let inflated:Int64, resumed:Int64, members:Int64
	var valid:Bool {
		inflated>=0 && resumed>=0 && members>=0 && inflated<=Int64.max-resumed && (resumed==0 || members>0)
	}
}

struct JobRecord: Identifiable, Codable, Equatable, Sendable {
	let id: UUID
	let kind: JobKind
	let title: String
	let startedAt: Date
	var updatedAt: Date
	var stage: String
	var status: JobStatus = .running
	var current: Int64?
	var total: Int64?
	var unit: JobUnit = .items
	var detail: String?
	// Only a matching live task in our background URLSession may be reattached on relaunch.
	// nil for CPU work and all explicit terminal results. Optional for journal compatibility.
	var awaitingSystemTransfer: Bool?
	// A private, fully-received package may be resumed; never use this for signing/device installation.
	var hasStagedArchive: Bool?
	var terminalReason: DiagnosticReason?
	var downloadRetryCount:Int?
	var downloadRetryAt:Date?
	var downloadRetryDeadline:Date?
	var archiveReuse:ArchiveReuseFacts?
    // Optional marker preserves the existing on-disk kind for older readers.
    var presentationPurpose: JobPresentationPurpose? = nil
    // Independent evidence, never a progress denominator: body measured by the durable URLSession inbox.
    var receivedPackageBytes:Int64? = nil
    var archiveRead:ArchiveReadLocation? = nil

	// Parked is a *received* private archive that no CPU consumer started. An interrupted
	// consumer has different consent semantics (iOS Stop and expiration may look identical).
	var isParkedImport: Bool {
		kind == .download && hasStagedArchive == true && awaitingSystemTransfer != true &&
		stage == TaskPhase.waitingImport.rawValue && (status == .running || status == .interrupted)
	}
	var requiresInboxConsent: Bool {
		kind == .download && status == .interrupted && hasStagedArchive == true && !isParkedImport
	}
	func canBeginInbox(_ trigger: InboxTrigger, generation: Int) -> Bool {
		guard kind == .download, (downloadRetryCount ?? 0) == generation,
			status == .running || status == .interrupted else { return false }
		if isParkedImport { return true }
		// Background launches can redeem only parked deliveries, never an interrupted consumer,
		// an unverified daemon request, or a user-initiated Files/sign/export/install action.
		if case .scheduled = trigger { return false }
		if requiresInboxConsent { return trigger == .userResume }
		return hasStagedArchive != true && awaitingSystemTransfer == true
	}

	// This is the fraction of the *current stage*, never a weighted estimate of the job.
	var fraction: Double? {
		guard let current, let total, total > 0, current >= 0, current <= total else { return nil }
		return Double(current) / Double(total)
	}
}

struct JobLedger {
	private(set) var records: [JobRecord] = []
	// A late delegate callback must not take a job back to a stage it already finished.
	private var retiredStages: [UUID: Set<String>] = [:]
	private var stageBeforeWaiting: [UUID: String] = [:]
	static let waitingStage = "Waiting for a slot"
	static let historyLimit = 40

	@discardableResult
	mutating func start(_ kind: JobKind, title: String, stage: String, id: UUID, systemTransfer: Bool = false, presentationPurpose: JobPresentationPurpose? = nil, now: Date = Date()) -> Bool {
		guard !records.contains(where: { $0.id == id }) else { return false }
		records.insert(JobRecord(id: id, kind: kind, title: String(title.prefix(180)), startedAt: now,
			updatedAt: now, stage: String(stage.prefix(120)), awaitingSystemTransfer: (kind == .download && systemTransfer) ? true : nil, presentationPurpose:presentationPurpose?.normalized(for:kind)), at: 0)
		return true
	}

	@discardableResult
	mutating func progress(_ id: UUID, stage rawStage: String, current: Int64?, total: Int64?, unit: JobUnit, now: Date = Date()) -> Bool {
		guard let i = records.firstIndex(where: { $0.id == id && $0.status == .running }) else { return false }
		let stage = String(rawStage.prefix(120))
		let old = records[i]
		if old.stage != stage {
			guard !(retiredStages[id]?.contains(stage) ?? false) else { return false }
			if stage == Self.waitingStage {
				stageBeforeWaiting[id] = old.stage
			} else if old.stage == Self.waitingStage {
				if let previous = stageBeforeWaiting.removeValue(forKey: id), previous != stage {
					retiredStages[id, default: []].insert(previous)
				}
			} else {
				retiredStages[id, default: []].insert(old.stage)
			}
		}
		let current = current.flatMap { $0 >= 0 ? $0 : nil }
		// An absent/zero Content-Length or an inconsistent server total must stay unknown.
		let total = total.flatMap { $0 > 0 && $0 >= (current ?? 0) ? $0 : nil }
		if stage == old.stage, unit == old.unit, let prior = old.current, (current ?? -1) < prior {
			return false
		}
		guard stage != old.stage || unit != old.unit || current != old.current || total != old.total else { return false }
		records[i].stage = stage
		if stage=="Downloading" {records[i].downloadRetryAt=nil}
		records[i].unit = unit
		records[i].current = current
		records[i].total = total
		records[i].updatedAt = now
		return true
	}

	@discardableResult
	mutating func end(_ id: UUID, status: JobStatus, detail: String?, reason: DiagnosticReason? = nil, archiveRead:ArchiveReadLocation? = nil, now: Date = Date()) -> Bool {
		guard status != .running, let i = records.firstIndex(where: { $0.id == id && $0.status == .running }) else { return false }
		records[i].status = status
		records[i].terminalReason = reason
        records[i].archiveRead = status == .failed ? archiveRead.flatMap { $0.valid ? $0:nil } : nil
		records[i].awaitingSystemTransfer = nil
		if status != .interrupted {records[i].downloadRetryAt=nil;records[i].downloadRetryDeadline=nil}
		if status != .interrupted { records[i].hasStagedArchive = nil }
		records[i].detail = detail.map { String($0.prefix(420)) }
		records[i].updatedAt = now
		retiredStages.removeValue(forKey: id)
		stageBeforeWaiting.removeValue(forKey: id)
		trim()
		return true
	}

	@discardableResult
	mutating func noteArchiveReuse(_ id:UUID,inflated:UInt64,resumed:UInt64,members:UInt64)->Bool {
		guard let a=Int64(exactly:inflated),let b=Int64(exactly:resumed),let m=Int64(exactly:members) else{return false}
		let facts=ArchiveReuseFacts(inflated:a,resumed:b,members:m)
		guard facts.valid,let i=records.firstIndex(where:{
			$0.id==id && $0.status == .running && ($0.kind == .importApp || $0.kind == .download) &&
			$0.awaitingSystemTransfer != true && $0.archiveReuse==nil
		}) else{return false}
		records[i].archiveReuse=facts
		// Do not touch current, total, stage or updatedAt: this must not generate a synthetic pace.
		return true
	}

	/// The caller must positively match this id to a real OS background transfer before invoking.
	mutating func restoreTransfer(_ id: UUID, now: Date = Date()) -> Bool {
		guard let i = records.firstIndex(where: {
			$0.id == id && $0.kind == .download && $0.hasStagedArchive != true && $0.awaitingSystemTransfer == true &&
			($0.status == .interrupted || $0.status == .running)
		}) else { return false }
		if records[i].status == .interrupted {
			// The daemon may have restarted the transfer at zero. Wait for its fresh byte counters.
			records[i].current = nil
			records[i].total = nil
		}
		records[i].terminalReason = nil
		records[i].status = .running
		records[i].updatedAt = now
		records[i].detail = nil
		return true
	}

	// Only a known live daemon transfer can request a retry. A native signing/install failure cannot.
	mutating func reserveDownloadRetry(_ id:UUID,previous:Int,at due:Date,deadline:Date,now:Date=Date())->Bool {
		guard (0..<3).contains(previous),due<=deadline,deadline>now,let i=records.firstIndex(where:{
			$0.id==id && $0.kind == .download && $0.status == .running && $0.awaitingSystemTransfer==true &&
			$0.hasStagedArchive != true && ($0.downloadRetryCount ?? 0)==previous
		}) else{return false}
		records[i].downloadRetryCount=previous+1;records[i].downloadRetryAt=due;records[i].downloadRetryDeadline=deadline
		records[i].updatedAt=now;records[i].stage="Waiting for network retry"
		records[i].current=nil;records[i].total=nil;records[i].unit = .bytes;retiredStages.removeValue(forKey:id)
		return true
	}

	func canRevokeDormant(_ id:UUID)->Bool {
		records.contains { $0.id==id && $0.kind == .download && $0.status == .interrupted &&
			($0.awaitingSystemTransfer==true || $0.hasStagedArchive==true) }
	}
	mutating func revokeDormant(_ id:UUID,now:Date=Date())->Bool {
		guard canRevokeDormant(id),let i=records.firstIndex(where:{$0.id==id}) else{return false}
		records[i].status = .cancelled;records[i].terminalReason = .userCancelled;records[i].detail=nil
		records[i].awaitingSystemTransfer=nil;records[i].hasStagedArchive=nil;records[i].downloadRetryAt=nil
		records[i].downloadRetryDeadline=nil;records[i].updatedAt=now;trim();return true
	}
	mutating func noteDetachedRetry(_ id:UUID)->Bool {
		guard let i=records.firstIndex(where:{$0.id==id && $0.status == .interrupted && $0.awaitingSystemTransfer==true &&
			($0.downloadRetryCount ?? 0)>0 && $0.terminalReason != .downloadSourceUnavailable}) else{return false}
		records[i].terminalReason = .downloadSourceUnavailable
		// A later genuine OS delivery may still reattach; absence is not proof of final failure.
		return true
	}

	/// A fresh URLSession delivery during suspension is not an execution grant. Call only after
	/// moving the complete private file into the inbox. No file path or source URL is persisted.
	mutating func parkInbox(_ id: UUID, generation: Int, receivedBytes:Int64?=nil, now: Date = Date()) -> Bool {
		guard let i = records.firstIndex(where: { $0.id == id && $0.canBeginInbox(.foreground, generation: generation) }),
			records[i].awaitingSystemTransfer == true, records[i].hasStagedArchive != true else { return false }
		records[i].status = .running; records[i].detail = nil; records[i].terminalReason = nil
		records[i].updatedAt = now; records[i].stage = TaskPhase.waitingImport.rawValue
        if let n=receivedBytes,n>=22 { records[i].receivedPackageBytes=n }
		records[i].hasStagedArchive = true; records[i].awaitingSystemTransfer = nil
		records[i].downloadRetryAt = nil; records[i].downloadRetryDeadline = nil
		records[i].current = nil; records[i].total = nil
		return true
	}

	/// Only for the inbox's verified unleased TTL removals, never an inaccessible/missing file.
	mutating func expireInbox(_ id: UUID, generation: Int) -> Bool {
		guard let i = records.firstIndex(where:{ $0.id == id && $0.canBeginInbox(.userResume, generation:generation) }) else { return false }
		records[i].status = .running // delegate to shared terminal transition, never launch a worker
		return end(id, status:.failed, detail:nil, reason:.inboxExpired)
	}

	/// Both an app-owned verified receipt and an authorized job are necessary.
	mutating func restoreInbox(_ id: UUID, trigger: InboxTrigger, generation: Int, receivedBytes:Int64?=nil, now: Date = Date()) -> Bool {
		guard let i = records.firstIndex(where: { $0.id == id && $0.canBeginInbox(trigger, generation: generation) })
			else { return false }
		retiredStages.removeValue(forKey:id); stageBeforeWaiting.removeValue(forKey:id)
		records[i].terminalReason = nil
		records[i].status = .running; records[i].detail = nil; records[i].updatedAt = now
		records[i].downloadRetryAt=nil;records[i].downloadRetryDeadline=nil
		records[i].hasStagedArchive = true; records[i].awaitingSystemTransfer = true
		records[i].stage = "Preparing"; records[i].current = nil; records[i].total = nil
        if let n=receivedBytes,n>=22 { records[i].receivedPackageBytes=n }
		return true
	}

	mutating func acceptTransferHandoff(_ id: UUID) -> Bool {
		guard let i = records.firstIndex(where: {
			$0.id == id && $0.status == .running && $0.awaitingSystemTransfer == true
		}) else { return false }
		records[i].awaitingSystemTransfer = nil
		return true
	}

	mutating func mergeRecovered(_ snapshot: [JobRecord], message: String) {
		var prior=JobLedger(); prior.recover(snapshot,message:message)
		let ids=Set(records.map(\.id))
		records.append(contentsOf:prior.records.filter { !ids.contains($0.id) })
		trim()
	}
	private mutating func trim() {
		// A long-running job may finish after many younger attempts. Keep its fresh terminal result,
		// while retaining the stable creation order of the visible records.
		let terminal = records.filter { $0.status != .running }
		guard terminal.count > Self.historyLimit else { return }
		let newest = terminal.sorted { $0.updatedAt > $1.updatedAt }
		// Do not evict positive authorization for an interrupted, still-live inbox receipt simply
		// because unrelated imports completed. Keep this extra reservation bounded even on bad clocks.
		let pending = newest.lazy.filter { $0.kind == .download && $0.status == .interrupted &&
			($0.hasStagedArchive == true || $0.awaitingSystemTransfer == true) }.prefix(16)
		let keep = Set(newest.prefix(Self.historyLimit).map(\.id)).union(pending.map(\.id))
		records.removeAll { $0.status != .running && !keep.contains($0.id) }
	}

	/// Cold launch never restarts a native install, reopens a document picker or repeats a signing side effect.
	/// Keep the last factual stage/checkpoint so a person can inspect it before retrying from the original entry.
	mutating func recover(_ snapshot: [JobRecord], message: String, now: Date = Date()) {
		var ids: Set<UUID> = []
		records = snapshot.filter { ids.insert($0.id).inserted }
		retiredStages.removeAll()
		stageBeforeWaiting.removeAll()
		for i in records.indices where records[i].status == .running {
			records[i].terminalReason = .relaunch
			records[i].status = .interrupted
			records[i].detail = message
			records[i].updatedAt = now
		}
		trim()
	}
}

/// Atomic replacement prevents an interrupted write from destroying the previous checkpoint.
/// Persist display metadata and counters only: no pairing data, bookmarks, download URLs, options or certificates.
struct JobJournal {
	let file: URL
	private struct Snapshot: Codable { let version: Int; let jobs: [JobRecord] }
	enum JournalError: Error { case unsupportedVersion, tooLarge }

	func read() throws -> [JobRecord] {
		do {
			let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
			guard (attributes[.size] as? NSNumber)?.intValue ?? 0 < 2_000_000 else { throw JournalError.tooLarge }
			let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
			guard saved.version == 1 || saved.version == 2 else { throw JournalError.unsupportedVersion }
			let clean = saved.jobs.map(Self.redacted)
			if saved.version == 1 { try write(clean) } // remove legacy raw titles/details even when idle
			return clean
		} catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
			return []
		}
	}

	static func redacted(_ source: JobRecord) -> JobRecord {
		JobRecord(id: source.id, kind: source.kind, title: "", startedAt: source.startedAt,
			updatedAt: source.updatedAt, stage: TaskPhase(rawValue: source.stage)?.rawValue ?? "In progress",
			status: source.status, current: source.current, total: source.total, unit: source.unit,
			detail: nil, awaitingSystemTransfer: source.awaitingSystemTransfer, hasStagedArchive: source.hasStagedArchive, terminalReason: source.terminalReason, downloadRetryCount:source.downloadRetryCount.flatMap{(1...3).contains($0) ? $0:nil}, downloadRetryAt:source.downloadRetryAt,downloadRetryDeadline:source.downloadRetryDeadline,archiveReuse:source.archiveReuse.flatMap{$0.valid ? $0:nil},presentationPurpose:source.presentationPurpose?.normalized(for:source.kind),
            receivedPackageBytes:source.kind == .download ? source.receivedPackageBytes.flatMap { $0>=22 ? $0:nil } : nil,
            archiveRead:source.status == .failed ? source.archiveRead.flatMap { $0.valid ? $0:nil }:nil)
	}

	/// A generation authorizes a second OS request. Make both the replacement file and its
	/// directory durable before the daemon sees resume(); ordinary progress checkpoints stay cheap.
	func writeDurably(_ jobs:[JobRecord])throws {
		try write(jobs)
		for (url,flags) in [(file,O_RDWR),(file.deletingLastPathComponent(),O_RDONLY|O_DIRECTORY)] {
			let fd=open(url.path,flags|O_NOFOLLOW|O_CLOEXEC)
			guard fd>=0 else{throw CocoaError(.fileWriteUnknown)}
			let ok=fsync(fd)==0;_ = close(fd);guard ok else{throw CocoaError(.fileWriteUnknown)}
		}
	}

	func write(_ jobs: [JobRecord]) throws {
		let directory = file.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		let data = try JSONEncoder().encode(Snapshot(version: 2, jobs: jobs.map(Self.redacted)))
		#if os(iOS)
		try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
		#else
		try data.write(to: file, options: .atomic)
		#endif
	}
}
