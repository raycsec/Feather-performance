// The single writer of operation status and the single source for the app UI and Live Activities.
import Combine
import Foundation
import OSLog
import UIKit

@MainActor
final class JobCenter: ObservableObject {
	static let shared = JobCenter()
	@Published private(set) var jobs: [JobRecord] = []
	@Published private(set) var executionModes: [UUID: JobExecutionMode] = [:]
	@Published private(set) var persistenceUnavailable = false
	@Published private(set) var capacity = JobCapacityState()
	private var schedulingWake:Task<Void,Never>?
	private var freeDisk:Int64?
	private var checkingDisk=false
	private var diskStamp = -Double.infinity
	private var memoryWarningUntil = -Double.infinity

	private var ledger = JobLedger()
	private var onCancel: [UUID: () -> Void] = [:]
	private var bootstrapped = false
    // A receipt/ActivityKit entry is not proof of a live network task. This
    // private in-process set only identifies attempts known to predate launch.
    private(set) var priorSystemTransferIDs: Set<UUID> = []
    private func notePriorSystemTransfers(_ records: [JobRecord]) {
        priorSystemTransferIDs.formUnion(records.lazy.filter {
            $0.kind == .download && $0.awaitingSystemTransfer == true && $0.hasStagedArchive != true &&
            ($0.status == .running || $0.status == .interrupted)
        }.map(\.id))
    }
	private var mayWrite = true
	private var pendingPublish = false
	private var lastPublish = -Double.infinity
	private var lastDiagnosticSample: [UUID: TimeInterval] = [:]
	private var lastCheckpoint = -Double.infinity
	private let launchTime = Date()
	private let writeQueue = DispatchQueue(label: "Feather.jobs.journal", qos: .utility)
	private let cleanupQueue = DispatchQueue(label: "Feather.jobs.cleanup", qos: .utility)
	private let journal: JobJournal
	private var observers: [NSObjectProtocol] = []
	private var admission = JobAdmission()
	private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

	private init() {
		let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		journal = JobJournal(file: support.appendingPathComponent("FeatherOperations/jobs-v1.json"))
	}

	/// Call once during didFinishLaunching, before accepting a URL, download or scene action.
	func bootstrap() {
		guard !bootstrapped else { return }
		bootstrapped = true
		do {
			let restored = try journal.read()
			notePriorSystemTransfers(restored)
			ledger.recover(restored, message: DiagnosticReason.relaunch.summaryAndNextStep)
			jobs = ledger.records
			let previous = Set(restored.filter { $0.status == .running }.map(\.id))
			for job in ledger.records where previous.contains(job.id) {
				JobDiagnostics.shared.record(DiagnosticEvent(.recovery, record: job, reason: .relaunch))
			}
			if restored.contains(where: { $0.status == .running }) { checkpoint(immediate: true) }
		} catch {
			// Do not overwrite an unreadable, protected or newer journal with an empty list.
			mayWrite = false
			JobDiagnostics.shared.record(DiagnosticEvent(.recovery, reason: .journalUnavailable))
			persistenceUnavailable = true
			Logger(subsystem: "Feather", category: "Jobs").error("Operation journal unreadable; preserving the original.")
		}
		let nc = NotificationCenter.default
		observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
			object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated { self?.checkpoint(immediate: true); JobDiagnostics.shared.flushSoon() }
			})
		_ = ProcessInfo.processInfo.thermalState // Required before subscribing to thermal changes.
		for name in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange,
                     UIApplication.didEnterBackgroundNotification,UIApplication.didBecomeActiveNotification] {
			observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
				MainActor.assumeIsolated { self?.admitWaitingJobs() }
			})
		}
		observers.append(nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated {
				FeatherMemoryBudget.noteMemoryWarning()
				self?.memoryWarningUntil=ProcessInfo.processInfo.systemUptime+120
				self?.admitWaitingJobs()
				DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.admitWaitingJobs() }
			}
		})
		cleanStaleWorkspaces()
	}

	/// IDs are unique *attempts*. A retry must issue a new UUID. A supplied ID is idempotent.
	@discardableResult
	func start(_ kind: JobKind, title: String, stage: String, id: UUID = UUID(), systemTransfer: Bool = false, presentationPurpose: JobPresentationPurpose? = nil, onCancel handler: (() -> Void)? = nil) -> UUID {
		bootstrap()
		guard ledger.start(kind, title: title, stage: stage, id: id, systemTransfer: systemTransfer, presentationPurpose:presentationPurpose) else { return id }
		onCancel[id] = handler
		log(.started, id)
		checkpoint(immediate: true)
		if !(kind == .download && systemTransfer) { beginProcessingTime(id, kind: kind) }
		publish()
		return id
	}

	/// Reattaching isn't restarting. Unknown/cancelled/completed IDs and interrupted CPU work are rejected.
	/// A URLSession delegate must identify a matching task in the app's existing background session.
	@discardableResult
	func restoreTransfer(_ id: UUID, title _: String, onCancel handler: (() -> Void)? = nil) -> Bool {
		bootstrap()
		let wasInterrupted = ledger.records.first(where: { $0.id == id })?.status == .interrupted
		guard ledger.restoreTransfer(id) else { return false }
		onCancel[id] = handler
		if wasInterrupted {
			log(.restored, id, reason: .resumedTransfer)
			checkpoint(immediate: true)
			publish()
		}
		return true
	}

	/// A pre-first-unlock launch is not proof a journal was empty. Reconcile old attempts without
	/// overwriting any fresh in-process action; never replace an unreadable/newer protected journal.
	func reconcileJournalAfterUnlock() -> Bool {
		bootstrap()
		guard persistenceUnavailable else { return true }
		guard UIApplication.shared.isProtectedDataAvailable else { return false }
		do {
			if !mayWrite {
				let restored = try journal.read()
				let currentIDs = Set(ledger.records.map(\.id))
				notePriorSystemTransfers(restored.filter { !currentIDs.contains($0.id) })
				ledger.mergeRecovered(restored,message:"Previous session was interrupted.")
				mayWrite=true
			}
			let current=ledger.records, store=journal
			try writeQueue.sync { try store.write(current) }
			persistenceUnavailable=false
			publish(); return true
		} catch { return false }
	}

	/// Called only for a filesystem-validated ready receipt in our app-owned inbox.
	func restoreInbox(_ id: UUID, trigger: InboxTrigger, generation: Int, receivedBytes:Int64, onCancel handler: @escaping () -> Void) -> Bool {
		bootstrap()
		guard mayWrite, !persistenceUnavailable else { return false }
		var next = ledger
		guard next.restoreInbox(id, trigger:trigger, generation:generation,receivedBytes:receivedBytes) else { return false }
		// Persist the consumed authorization BEFORE work starts. If the process then dies
		// (including force-quit), recovery cannot replay this consumer without a tap.
		let snapshot = next.records, store = journal
		do { try writeQueue.sync { try store.writeDurably(snapshot) } }
		catch { persistenceUnavailable = true; return false }
		ledger = next; onCancel[id] = handler
		log(.restored, id, reason: .resumedTransfer); publish()
		return true
	}

	func expiredInbox(_ id: UUID, generation: Int) {
		guard ledger.expireInbox(id, generation:generation) else { return }
		onCancel.removeValue(forKey:id)
		log(.ended, id, reason:.inboxExpired)
		checkpoint(immediate:true); publish()
	}


	/// Do not ask the OS to schedule work until the *exact* private receipt generation is
	/// journaled. Receiving a network callback in background does not grant CPU time.
	func parkInbox(_ id: UUID, generation: Int, receivedBytes:Int64, onCancel handler: @escaping () -> Void) -> Bool {
		guard mayWrite, !persistenceUnavailable else { return false }
		var next = ledger
		guard next.parkInbox(id, generation:generation,receivedBytes:receivedBytes) else { return false }
		let snapshot = next.records, store = journal
		do { try writeQueue.sync { try store.writeDurably(snapshot) } }
		catch { persistenceUnavailable = true; return false }
		ledger = next; onCancel[id] = handler
		log(.phase, id); publish()
		return true
	}


	// Flush authorization for the new generation BEFORE resuming its OS task. No raw request or
	// resume data is ever serialized; an inaccessible/failed journal means no automatic dispatch.
	func reserveDownloadRetry(_ id:UUID,previous:Int,due:Date,deadline:Date)->Bool {
		guard mayWrite,!persistenceUnavailable else{return false}
		var updated=ledger
		guard updated.reserveDownloadRetry(id,previous:previous,at:due,deadline:deadline) else{return false}
		let snapshot=updated.records,store=journal
		do {try writeQueue.sync {try store.writeDurably(snapshot)}} catch {persistenceUnavailable=true;return false}
		ledger=updated;log(.phase,id);publish();return true
	}

	func noteDetachedRetry(_ id:UUID) {
		if ledger.noteDetachedRetry(id) {log(.recovery,id,reason:.downloadSourceUnavailable);checkpoint(immediate:true);publish()}
	}
	func requestProcessingTime(_ id: UUID, scheduled: Bool = false) {
		guard ledger.acceptTransferHandoff(id) else { return }
		checkpoint(immediate: true)
		if scheduled { executionModes[id] = .scheduled; log(.scheduledImportGranted,id) }
		else { beginProcessingTime(id, kind: .download) }
		publish()
	}

	private func beginProcessingTime(_ id: UUID, kind: JobKind) {
		// Only fixed operation names are sent to system/lock-screen UI, never file names or error messages.
		#if !targetEnvironment(macCatalyst)
		let publicOperation = kind.publicOperation(ledger.records.first { $0.id == id }?.presentationPurpose)
        let mode = BackgroundTaskManager.shared.start(id, operation:publicOperation, granted: { [weak self] in
			self?.executionModes[id] = .continued; self?.log(.continuedGranted,id)
		}, expired: { [weak self] in
			self?.interrupt(id, message: DiagnosticReason.backgroundTimeExpired.summaryAndNextStep, reason: .backgroundTimeExpired)
		})
		executionModes[id] = mode
		if mode == .requested { log(.continuedRequested,id) }
		else { log(mode == .finite ? .finiteRuntime : .foregroundOnly,id) }
		#endif
	}

	/// Acquire before starting CPU or staging I/O, not after dispatching it. Call release on **all**
	/// paths only after native code exits. Cancellation cannot preempt an in-flight native signer.
	func acquire(_ id: UUID, resource: JobResource, inputBytes:Int64?=nil, minimumScratchBytes:Int64?=nil) async throws {
		try checkRunning(id)
		try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				do { try checkRunning(id) }
				catch { continuation.resume(throwing: error); return }
				guard admission.enqueue(id, resource: resource,inputBytes:inputBytes,minimumScratchBytes:minimumScratchBytes) else {
					continuation.resume(throwing: admission.knows(id) ? JobSchedulingError.alreadyAcquired : JobSchedulingError.queueFull)
					return
				}
				waiters[id] = continuation
				admitWaitingJobs()
				if waiters[id] != nil {
					progress(id, stage: JobLedger.waitingStage)
					log(.queued,id)
				}
			}
		} onCancel: {
			Task { @MainActor [weak self] in self?.withdraw(id) }
		}
		// Cancellation or expiry can win between a grant and the caller resuming. Don't leak the grant.
		do { try checkRunning(id) }
		catch { release(id); throw error }
	}

	func release(_ id: UUID) {
		admission.release(id)
		admitWaitingJobs()
	}

	private func withdraw(_ id: UUID) {
		admission.withdraw(id)
		waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
		admitWaitingJobs()
	}

	private func admitWaitingJobs() {
		let info=ProcessInfo.processInfo, now=ProcessInfo.processInfo.systemUptime
		// Volume queries can block on a provider/disk. Only query our own private staging volume on a worker.
		if !admission.pending.isEmpty, !checkingDisk, now-diskStamp>4 {
			checkingDisk=true
			let root=FileManager.default.temporaryDirectory
			Task {
				let bytes=await Task.detached(priority:.utility) {
					((try? FileManager.default.attributesOfFileSystem(forPath:root.path)[.systemFreeSize]) as? NSNumber)?.int64Value
				}.value
				freeDisk=bytes;diskStamp=ProcessInfo.processInfo.systemUptime;checkingDisk=false;admitWaitingJobs()
			}
		}
		let mem=FMBAvailableBytes()
		let env=JobEnvironment(foreground:UIApplication.shared.applicationState == .active,cores:info.activeProcessorCount,
			thermal:info.thermalState != .nominal,lowPower:info.isLowPowerModeEnabled,memoryWarning:now<memoryWarningUntil,
			availableMemory:mem==0 ? nil:mem,freeDisk:now-diskStamp<=10 ? freeDisk:nil,diskProbePending:checkingDisk)
		let result=admission.admit(env,now:now)
		for id in result.grants {log(.admitted,id);waiters.removeValue(forKey:id)?.resume()}
		for id in result.rejectSpace { waiters.removeValue(forKey:id)?.resume(throwing:JobSchedulingError.noScratchSpace) }
		let state=admission.summary(env)
		if capacity != state {capacity=state}
		schedulingWake?.cancel();schedulingWake=nil
		if !admission.pending.isEmpty {
			let delay=min(result.wakeAfter ?? 5,5)
			schedulingWake=Task { @MainActor [weak self] in
				do {try await Task.sleep(nanoseconds:UInt64(max(0.02,delay)*1e9))} catch {return}
				self?.admitWaitingJobs()
			}
		}
	}

	func canCancel(_ id: UUID) -> Bool { onCancel[id] != nil || waiters[id] != nil || (!persistenceUnavailable && ledger.canRevokeDormant(id)) }
	/// A workflow may switch from a cancellable download to a non-preemptible native commit.
	func setCancellation(_ id: UUID, handler: (() -> Void)?) {
		guard ledger.records.contains(where: { $0.id == id && $0.status == .running }) else { return }
		onCancel[id] = handler
		objectWillChange.send()
	}

	func checkRunning(_ id: UUID) throws {
		guard ledger.records.contains(where: { $0.id == id && $0.status == .running }) else { throw CancellationError() }
		try Task.checkCancellation()
	}

	func progress(_ id: UUID, stage: String, current: Int64? = nil, total: Int64? = nil, unit: JobUnit = .items) {
		if waiters[id] != nil, stage != JobLedger.waitingStage { return }
		let priorStage = ledger.records.first(where: { $0.id == id })?.stage
		guard ledger.progress(id, stage: stage, current: current, total: total, unit: unit) else { return }
		let changedStage = priorStage != stage
		let now = ProcessInfo.processInfo.systemUptime
		if changedStage || now - (lastDiagnosticSample[id] ?? -.infinity) >= 5 {
			lastDiagnosticSample[id] = now
			log(changedStage ? .phase : .sample, id)
		}
		if changedStage || now - lastCheckpoint >= 2 { checkpoint(immediate: false) }
		if changedStage || now - lastPublish >= 0.25 { publish() }
		else if !pendingPublish {
			pendingPublish = true
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
				guard let self, self.pendingPublish else { return }
				self.publish()
			}
		}
	}

	func finish(_ id: UUID, detail: String? = nil) { end(id, .succeeded, detail) }
	/// The transport finished, but iOS has not given Feather a verified installation result.
	func handoff(_ id: UUID, detail: String) { end(id, .handedOff, detail) }
	func fail(_ id: UUID, message: String, reason: DiagnosticReason = .workerFailed, local: DiagnosticLocal? = nil) { end(id, .failed, message, reason: reason, local: local) }
	func cancel(_ id: UUID) {
		// A user can revoke dormant download authorization even before the daemon reattaches.
		if ledger.canRevokeDormant(id) {
			guard mayWrite,!persistenceUnavailable else{return}
			var updated=ledger;guard updated.revokeDormant(id) else{return}
			let snapshot=updated.records,store=journal
			do {try writeQueue.sync {try store.writeDurably(snapshot)}} catch {persistenceUnavailable=true;return}
			ledger=updated;log(.ended,id,reason:.userCancelled);publish()
			DownloadManager.shared.revokeDormant(id);return
		}
		cancelRunning(id)
	}
	func cancelRunning(_ id: UUID) { end(id, .cancelled, nil) }
	func interrupt(_ id: UUID, message: String, reason: DiagnosticReason = .interrupted) { end(id, .interrupted, message, reason: reason) }

	private func end(_ id: UUID, _ status: JobStatus, _ detail: String?, reason override: DiagnosticReason? = nil, local: DiagnosticLocal? = nil) {
		let reason: DiagnosticReason
		switch status {
		case .succeeded: reason = .finished
		case .handedOff: reason = .deliveredToSystem
		case .cancelled: reason = .userCancelled
		case .interrupted: reason = .interrupted
		case .failed: reason = .workerFailed
		case .running: return
		}
		let resolved = override ?? reason
		guard ledger.end(id, status: status, detail: detail, reason: resolved, archiveRead:local?.archiveRead) else { return }
		log(.ended, id, reason: resolved, local: local)
		lastDiagnosticSample.removeValue(forKey: id)
		withdraw(id) // Active slots remain held until their workers really return.
		let stopWorker = onCancel.removeValue(forKey: id)
		// Flush before releasing the system assertion. A cancelled daemon retry may outlive this process.
		checkpoint(immediate: true,durable:status == .cancelled && ledger.records.first(where:{$0.id==id})?.kind == .download)
		#if !targetEnvironment(macCatalyst)
		// The BG grant protects the app's work only. On an OTA handoff close the *transfer* grant
		// after explicitly labelling that handoff; the ledger never claims installation succeeded.
		let final = ledger.records.first(where: { $0.id == id })?.publicState(activeCount: 0).terminalActivitySnapshot()
		BackgroundTaskManager.shared.stop(id, status: status, final: final)
		#endif
		executionModes.removeValue(forKey:id)
		publish()
		if status == .cancelled || status == .interrupted { stopWorker?() }
	}

	func noteArchiveReuse(_ id:UUID,inflated:UInt64,resumed:UInt64,members:UInt64) {
		guard ledger.noteArchiveReuse(id,inflated:inflated,resumed:resumed,members:members) else{return}
		log(.archiveFacts,id);checkpoint(immediate:true);publish()
	}

	func noteInput(_ id: UUID, archive: URL? = nil, bundleID: String? = nil) {
		let local = DiagnosticLocal(archive: archive, bundleID: bundleID)
		if !local.isEmpty { log(.context, id, local: local) }
	}

	func issue(_ id: UUID, reason: DiagnosticReason) -> JobIssue {
		let job = ledger.records.first(where: { $0.id == id })
		// A late worker error cannot rewrite the authoritative expiry/cancellation result.
		if let issue = job?.visibleIssue { return issue }
		let actual = job?.status == .cancelled ? DiagnosticReason.userCancelled : reason
		return JobIssue(id: id, phase: job.flatMap { TaskPhase(rawValue: $0.stage) }, reason: actual)
	}

	private func log(_ action: DiagnosticAction, _ id: UUID, reason: DiagnosticReason? = nil, local: DiagnosticLocal? = nil) {
		guard let job = ledger.records.first(where: { $0.id == id }) else { return }
		let rate = action == .sample ? JobPaceStore.shared.timing(for: job).1?.unitsPerSecond : nil
		JobDiagnostics.shared.record(DiagnosticEvent(action, record: job, reason: reason, rate: rate, local: local))
	}

	private func publish() {
		pendingPublish = false
		lastPublish = ProcessInfo.processInfo.systemUptime
		jobs = ledger.records
		#if !targetEnvironment(macCatalyst)
		for job in ledger.records where executionModes[job.id] == .continued {
			BackgroundTaskManager.shared.report(job)
		}
		#endif
	}

	private func checkpoint(immediate: Bool,durable:Bool=false) {
		guard mayWrite else { return }
		lastCheckpoint = ProcessInfo.processInfo.systemUptime
		let snapshot = ledger.records
		let store = journal
		let write: @Sendable () -> Void = { [weak self] in
			do { if durable {try store.writeDurably(snapshot)} else {try store.write(snapshot)} }
			catch {
				Logger(subsystem: "Feather", category: "Jobs").error("Failed to checkpoint operation state.")
				Task { @MainActor in self?.persistenceUnavailable = true }
			}
		}
		if immediate { writeQueue.sync(execute: write) }
		else { writeQueue.async(execute: write) }
	}

	var abandonedSharedWorkspaceCutoff: Date { launchTime }
	var staleWorkspaceCutoff: Date { launchTime.addingTimeInterval(-24 * 60 * 60) }

	func cleanStaleWorkspaces() {
		guard !ledger.records.contains(where: { $0.status == .running }) else { return }
		// No prior-process operation is resumed with its old staging folder; new attempts use fresh UUIDs.
		let cutoff = staleWorkspaceCutoff, sharedCutoff = launchTime
		let root = FileManager.default.temporaryDirectory
		cleanupQueue.async {
			let count = JobWorkspaceCleaner.sweep(root: root, before: cutoff, protectedNames: WorkspaceUseLease.active, sharedBefore:sharedCutoff)
			JobDiagnostics.shared.record(DiagnosticEvent(.housekeeping, reason: .cleanupSweep, itemCount: Int64(count)))
		}
	}
}

private enum JobSchedulingError: DiagnosticReasonProviding {
	case alreadyAcquired,queueFull,noScratchSpace
	var diagnosticReason:DiagnosticReason {
		switch self {case .noScratchSpace:return .preflightSpace;case .queueFull:return .schedulerCapacity;case .alreadyAcquired:return .workerFailed}
	}
}
