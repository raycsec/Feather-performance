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
	private var suppressed = false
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
		Publishers.CombineLatest(JobCenter.shared.$jobs, JobCenter.shared.$executionModes)
			.sink { [weak self] _ in self?.schedule() }
			.store(in: &observers)
		NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
			.receive(on: DispatchQueue.main)
			.sink { [weak self] _ in self?.deniedID = nil; self?.schedule() }
			.store(in: &observers)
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

	private var restored = false
	private func synchronize() async {
		if !restored {
			restored = true
			for previous in Live.activities {
				// This process never replays an operation from stale Live Activity data.
				await end(previous, state: nil)
			}
		}

		let center = JobCenter.shared
        let job: JobRecord, activeCount: Int
        switch selector.select(center.jobs, modes: center.executionModes, primary: primaryID,
                               ownsActivity: activity != nil, now: ProcessInfo.processInfo.systemUptime) {
        case .idle:
            stopWake()
            if let activity {
                let final = center.jobs.first(where: { $0.id == primaryID && $0.status != .running })?
                    .publicState(activeCount: 0).terminalActivitySnapshot()
                await end(activity, state: final)
            }
            activity = nil; lastState = nil; primaryID = nil; suppressed = false; deniedID = nil
            return
        case .wait(let seconds):
            wakeIfNeeded(after: seconds); return
        case .show(let selected, let count):
            job = selected; activeCount = count
        }

		if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
			self.activity = nil
			suppressed = true // Never resurrect an activity dismissed by the user.
		}
		guard !suppressed, ActivityAuthorizationInfo().areActivitiesEnabled else { return }

		let state = JobPaceStore.shared.publicSnapshot(for: job, activeCount: activeCount)
		let now = ProcessInfo.processInfo.systemUptime
		if let activity {
			guard lastState != state || primaryID != job.id else { return }
			// Coalesce bytes/entry ticks into at most one update every two seconds.
			// Switching tasks or stages and ending an activity bypass this delay.
			let wait = 2 - (now - lastSent)
			if wait > 0, lastState?.phase == state.phase, primaryID == job.id {
				wakeIfNeeded(after: wait)
				return
			}
			stopWake()
			if #available(iOS 16.2, *) {
				await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(state.estimate == nil ? 120 : 12)))
			} else {
				await activity.update(using: state)
			}
		} else {
			guard UIApplication.shared.applicationState == .active, deniedID != job.id else { return }
			do {
				if #available(iOS 16.2, *) {
					activity = try Live.request(attributes: FeatherTaskAttributes(), content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(state.estimate == nil ? 120 : 12)), pushType: nil)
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
