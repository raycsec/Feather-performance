#if !targetEnvironment(macCatalyst)
import BackgroundTasks
import Foundation
import UIKit

/// Foreground user action stays owned by its worker; this manager owns only the optional OS grant.
@MainActor
final class BackgroundTaskManager {
	static let shared = BackgroundTaskManager()
	private var assertions: [UUID: UIBackgroundTaskIdentifier] = [:]
	private var expiration: [UUID: () -> Void] = [:]
	private var generations: [UUID: UUID] = [:]
	private var nativeIDs: [UUID: String] = [:]
	private var nativeTasks: [UUID: BGTask] = [:]
	private var lastReported: [UUID: PublicTaskState] = [:]

	/// A successful submit is a request, not a delivered grant. The caller distinguishes them.
	func start(_ id: UUID, kind: JobKind, granted: @escaping () -> Void, expired: @escaping () -> Void) -> JobExecutionMode {
		let generation=UUID()
		generations[id]=generation; expiration[id] = expired
		let title: String
		switch kind {
		case .download: title = NSLocalizedString("Downloading", comment: "")
		case .importApp: title = NSLocalizedString("Importing", comment: "")
		case .sign: title = NSLocalizedString("Signing", comment: "")
		case .install: title = NSLocalizedString("Installing", comment: "")
		case .export: title = NSLocalizedString("Exporting", comment: "")
		}
		if #available(iOS 26.0, *), UIApplication.shared.applicationState == .active,
			let bundleID = Bundle.main.bundleIdentifier {
			let key = "\(bundleID).userTask.\(UUID().uuidString)" // New grant generation even for a resumed inbox job.
			// Continued processing (unlike deferred BGProcessingTask) supports dynamic identifiers
			// registered for a specific user action. The plist permits $(PRODUCT_BUNDLE_IDENTIFIER).userTask.*.
			let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: key, using: .main) { [weak self] task in
				MainActor.assumeIsolated {
					guard let self, let native = task as? BGContinuedProcessingTask,
						self.nativeIDs[id] == key, self.expiration[id] != nil
					else {
						// A short operation can finish before the scheduler delivers its grant.
						let status = JobCenter.shared.jobs.first(where: { $0.id == id })?.status
						if status == .handedOff, let native = task as? BGContinuedProcessingTask {
							native.updateTitle(TaskWords.text("Sending package"), subtitle: TaskWords.text("Handed to system"))
						}
						task.setTaskCompleted(success: status == .succeeded || status == .handedOff)
						return
					}
					self.nativeTasks[id] = native
					granted()
					native.expirationHandler = { [weak self] in
						Task { @MainActor in self?.expire(id,generation) }
					}
					if let record = JobCenter.shared.jobs.first(where: { $0.id == id }) {
						self.report(record)
					}
				}
			}
			if registered {
				let request = BGContinuedProcessingTaskRequest(identifier: key, title: title,
					subtitle: NSLocalizedString("In progress", comment: "Foreground user action"))
				request.strategy = .fail // Already working; never enqueue a second execution for later.
				do {
					try BGTaskScheduler.shared.submit(request)
					nativeIDs[id] = key
					return .requested
				} catch {
					// Refused/unsupported: still run in the foreground with only UIKit's finite grace time.
				}
			}
		}

		let assertion = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in
			MainActor.assumeIsolated { self?.expire(id,generation) }
		}
		guard assertion != .invalid else { return .foreground }
		assertions[id] = assertion
		return .finite
	}

	func report(_ job: JobRecord) {
		guard #available(iOS 26.0, *), let task = nativeTasks[job.id] as? BGContinuedProcessingTask else { return }
		let state = JobPaceStore.shared.publicSnapshot(for: job, activeCount: 1)
		guard lastReported[job.id] != state else { return }
		lastReported[job.id] = state
		let subtitle = [state.heading, state.percent, state.measurement, state.sampleSpeed, state.sampleETA].compactMap { $0 }.joined(separator: " · ")
		task.updateTitle(state.operation.title, subtitle: subtitle)
		if let total = job.total, let current = job.current, job.fraction != nil {
			task.progress.totalUnitCount = total
			task.progress.completedUnitCount = current
		} else {
			// Foundation Progress uses a negative total for indeterminate work. Do not fabricate ticks
			// during signing, waiting for system confirmation, or transfers without Content-Length.
			task.progress.completedUnitCount = 0
			task.progress.totalUnitCount = -1
		}
	}

	func stop(_ id: UUID, success: Bool, handedOff: Bool = false) {
		expiration.removeValue(forKey: id)
		generations.removeValue(forKey:id)
		lastReported.removeValue(forKey: id)
		if let task = nativeTasks.removeValue(forKey: id) {
			task.expirationHandler = nil
			if #available(iOS 26.0, *), handedOff, let native = task as? BGContinuedProcessingTask {
				native.updateTitle(TaskWords.text("Sending package"), subtitle: TaskWords.text("Handed to system"))
			}
			task.setTaskCompleted(success: success)
			nativeIDs.removeValue(forKey: id)
		} else if let key = nativeIDs.removeValue(forKey: id) {
			BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: key)
		}
		if let assertion = assertions.removeValue(forKey: id) {
			UIApplication.shared.endBackgroundTask(assertion)
		}
	}

	private func expire(_ id: UUID, _ generation:UUID) {
		// JobCenter records the checkpoint and cancels/interrupts the worker before a retry can be issued.
		// Expiration races with normal completion; both routes are main-actor isolated and idempotent.
		guard generations[id] == generation, let handler = expiration[id] else { return }
		handler()
		stop(id, success: false)
	}
}
#endif

/// In-memory evidence only. Never restore a grant from a prior process or from a Live Activity.
enum JobExecutionMode: Equatable { case requested, continued, scheduled, finite, foreground }
