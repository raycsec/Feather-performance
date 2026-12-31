// ActivityKit presents snapshots; it does not keep the signing process alive.
#if os(iOS) && canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit
import Combine
import UIKit

@available(iOS 16.1, *)
@MainActor
final class JobLiveActivity {
	static let shared = JobLiveActivity()
	private typealias Live = Activity<FeatherTaskAttributes>

	private var observers = Set<AnyCancellable>()
	private var activity: Live?
	private var primaryID: UUID?
	private var lastState: PublicTaskState?
	private var lastSent: TimeInterval = 0
	private var bindings=JobActivityBindings()
    private var loadedBindings=false, hasReadFailed=false, writesUnavailable=false
    private var eligibleRecovered: UUID?
    private var startupDeadline: TimeInterval?
    private let bindingStore=JobActivityBindingStore(FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("FeatherActivityPresentation",isDirectory:true).appendingPathComponent("link-v1.json"))
	private var deniedID: UUID?
	private var pending = false
	private var syncing = false
	private var wake: Task<Void, Never>?
	private var wakeAt: TimeInterval?
	private var selector = JobActivitySelection()

	func start() {
		guard observers.isEmpty else { return }

		// The ledger reclassifies incomplete previous-session work on launch.
		// Reconcile any surviving lock-screen activity against that ledger.
		Publishers.CombineLatest3(JobCenter.shared.$jobs, JobCenter.shared.$executionModes, DownloadManager.shared.$activityTransferInventory)
			.sink { [weak self] _ in self?.schedule() }
			.store(in: &observers)
		NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
			.receive(on: DispatchQueue.main)
			.sink { [weak self] _ in self?.deniedID = nil; self?.hasReadFailed = false; self?.schedule() }
			.store(in: &observers)
        NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.hasReadFailed=false;self?.schedule() }
            .store(in:&observers)
	}

	private func schedule() {
		pending = true
		guard !syncing else { return }
		syncing = true
		// Published emits before the mutation. One main-actor turn coalesces both
		// the task and native BGContinuedProcessingTask ownership changes.
		Task {
			while pending {
				pending = false
				await synchronize()
			}
			syncing = false
		}
	}

    /// Save only on owner/suppression changes; ordinary byte updates never write a sidecar.
    private func save(_ next:JobActivityBindings) async -> Bool {
        if next==bindings { return true }
        do { try await bindingStore.save(next);bindings=next;return true }
        catch { writesUnavailable=true; return false } // Fail closed for this presentation session; do not touch workers.
    }

    private var restored = false
    private func reconcile(_ center:JobCenter) async -> Bool {
        guard !center.persistenceUnavailable, !hasReadFailed else{return false}
        if !loadedBindings {
            do { bindings=try await bindingStore.read(); loadedBindings=true }
            catch { hasReadFailed=true;return false } // Do not overwrite a protected or newer sidecar.
        }
        var next=bindings
        let live=Live.activities
        let link=bindings.current
        let tracked=link.flatMap { item in live.first(where: { $0.id == item.activity }) }
        for stray in live where stray.id != tracked?.id { await end(stray,state:nil) }
        if let link {
            let row=center.jobs.first(where:{$0.id==link.job.id})
            let present=tracked.map{$0.activityState == .active || $0.activityState == .stale} ?? false
            let now=ProcessInfo.processInfo.systemUptime
            let deadline=startupDeadline ?? now+4
            startupDeadline=deadline
            let payload: PublicTaskState?
            if #available(iOS 16.2, *) {payload=tracked?.content.state}
            else {payload=tracked?.contentState}
            let decision=JobActivityRecovery.decide(link:link,job:row,live:present,publicState:payload,
                permitted:next.permits(link.job.id) && ActivityAuthorizationInfo().areActivitiesEnabled,
                systemOwns:center.executionModes[link.job.id] == .continued,
                matched:DownloadManager.shared.activityTransferInventory,mayWait:now<deadline)
            switch decision {
            case .waitForInventory:
                wakeIfNeeded(after:max(0.001,deadline-now));return false
            case .adopt:
                activity=tracked; primaryID=link.job.id; eligibleRecovered=link.job.id
                // Force a fresh projection; never copy counters/estimates from the OS card.
                lastState=nil;lastSent=0
            case .endFinal:
                if let tracked { await end(tracked,state:row?.publicState(activeCount:0).terminalActivitySnapshot()) }
                next.current=nil
            case .endSilently,.suppressSameAttempt:
                if let tracked { await end(tracked,state:nil) }
                if decision == .suppressSameAttempt { next.avoidRestart(link.job.id) }
                next.current=nil
            }
        }
        next.prune(center.jobs)
        if !(await save(next)) {hasReadFailed=true;return false}
        restored=true;startupDeadline=nil
        return true
    }

    private func synchronize() async {
        let center=JobCenter.shared
        guard !writesUnavailable else{return}
        if !restored { guard await reconcile(center) else{return} }
        var next=bindings;next.prune(center.jobs)
        if let previous=activity, previous.activityState == .dismissed || previous.activityState == .ended {
            // No resurrection of the same operation, and no claim about why it disappeared.
            if let primaryID { next.avoidRestart(primaryID) }
            next.current=nil;activity=nil;primaryID=nil;lastState=nil;eligibleRecovered=nil
        }
        if !(await save(next)) {return}
        let displayJobs=center.jobs.filter { bindings.permits($0.id) }
        let job: JobRecord, activeCount: Int
        switch selector.select(displayJobs, modes:center.executionModes, primary:primaryID,
                               ownsActivity:activity != nil, now:ProcessInfo.processInfo.systemUptime,canOwn:{
            !center.priorSystemTransferIDs.contains($0.id) || $0.id == self.eligibleRecovered
        }) {
        case .idle:
            stopWake()
            if let activity {
                let final = center.jobs.first(where: { $0.id == primaryID && $0.status != .running })?
                    .publicState(activeCount: 0).terminalActivitySnapshot()
                await end(activity, state: final)
            }
            activity = nil; lastState = nil; primaryID = nil; deniedID = nil; eligibleRecovered=nil
            var cleared=bindings;cleared.current=nil;_ = await save(cleared)
            return
        case .wait(let seconds):
            wakeIfNeeded(after: seconds); return
        case .show(let selected, let count):
            job = selected; activeCount = count
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            if let activity { await end(activity,state:nil);self.activity=nil;primaryID=nil;lastState=nil }
            return
        }

		let state = JobPaceStore.shared.publicSnapshot(for: job, activeCount: activeCount)
		let now = ProcessInfo.processInfo.systemUptime
		if let activity {
			let key=JobActivityKey(job)
            guard lastState != state || primaryID != job.id || bindings.current?.job != key else { return }
			// Coalesce bytes/entry ticks into at most one update every two seconds.
			// Switching tasks or stages and ending an activity bypass this delay.
			let wait = 2 - (now - lastSent)
			if wait > 0, lastState?.phase == state.phase, primaryID == job.id {
				wakeIfNeeded(after: wait)
				return
			}
			stopWake()
            // Invalidate the previous owner BEFORE publishing another job into
            // the same OS activity. A crash between these steps leaves no
            // ambiguous binding to adopt. On storage failure, never switch it.
            if let bound=bindings.current,bound.job != key {
                var detached=bindings;detached.current=nil
                guard await save(detached) else {
                    await end(activity,state:nil);self.activity=nil;primaryID=nil;lastState=nil
                    return
                }
            }
            guard center.jobs.contains(where:{ $0.id==job.id && $0.startedAt==job.startedAt && $0.status == .running }),
                  center.executionModes[job.id] != .continued else { pending=true;return }
            if #available(iOS 16.2, *) {
				await activity.update(ActivityContent(state: state, staleDate: state.staleDeadline))
			} else {
				await activity.update(using: state)
			}
		} else {
			guard UIApplication.shared.applicationState == .active, deniedID != job.id else { return }
			do {
				if #available(iOS 16.2, *) {
					activity = try Live.request(attributes: FeatherTaskAttributes(), content: ActivityContent(state: state, staleDate: state.staleDeadline), pushType: nil)
				} else {
					activity = try Live.request(attributes: FeatherTaskAttributes(), contentState: state, pushType: nil)
				}
			} catch {
				// Denied or system budget exhausted: retain the in-app presentation.
				// Retry once on the next foreground session, not on every byte.
				deniedID = job.id
				return
			}
		}
		primaryID = job.id; lastState = state; lastSent = now
        if let activity {
            var rebound=bindings; rebound.current=JobActivityLink(activity:activity.id,job:JobActivityKey(job))
            if !(await save(rebound)) {
                // The running worker remains untouched. Never associate a different job
                // with a durable old binding when persistence is unavailable.
                await end(activity,state:nil);self.activity=nil;primaryID=nil;lastState=nil
                deniedID=job.id
            }
        }
	}

    private func stopWake() { wake?.cancel(); wake = nil; wakeAt = nil }
    // One timer for both ordinary sample coalescing and request -> grant grace.
    // Earlier phase/owner transitions are still scheduled immediately.
    private func wakeIfNeeded(after seconds: TimeInterval) {
        let due = ProcessInfo.processInfo.systemUptime + seconds
        if let wakeAt, wakeAt <= due { return }
        stopWake(); wakeAt = due
        wake = Task {
            do { try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
            catch { return }
            wake = nil; wakeAt = nil; schedule()
        }
    }

	private func end(_ activity: Live, state: PublicTaskState?) async {
		let policy: ActivityUIDismissalPolicy = state?.terminalSymbol == nil ? .immediate : .after(Date().addingTimeInterval(30))
		if #available(iOS 16.2, *) {
			await activity.end(state.map { ActivityContent(state: $0, staleDate: nil) }, dismissalPolicy: policy)
		} else {
			await activity.end(using: state, dismissalPolicy: policy)
		}
	}
}
#endif
