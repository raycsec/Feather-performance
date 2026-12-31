import SwiftUI
import Combine

@MainActor
final class JobPaceStore {
	static let shared = JobPaceStore()
	private var windows: [UUID: JobPaceWindow] = [:]
	private var updates: AnyCancellable?

	func start() {
		guard updates == nil else { return }
		updates = JobCenter.shared.$jobs.sink { [weak self] jobs in
			guard let self else { return }
			let active = jobs.filter { $0.status == .running }
			let ids = Set(active.map(\.id))
			windows = windows.filter { ids.contains($0.key) }
			let now = ProcessInfo.processInfo.systemUptime
			for job in active {
				windows[job.id, default: JobPaceWindow(job: job)].record(job, at: now)
			}
		}
	}

	func publicSnapshot(for job: JobRecord, activeCount: Int) -> PublicTaskState {
		var state = job.publicState(activeCount: activeCount)
		state.estimate = timing(for: job).1
		return state
	}

	func timing(for job: JobRecord) -> (Date?, JobPace?) {
		guard let window = windows[job.id], window.stage == job.stage else { return (nil, nil) }
		return (window.stageStartedAt, window.estimate(for: job, at: ProcessInfo.processInfo.systemUptime))
	}
}

struct JobTimingView: View {
	@Environment(\.scenePhase) private var scenePhase
	let job: JobRecord
	var compact = false

	var body: some View {
		Group {
			if job.status == .running && scenePhase == .active {
				// Refresh labels for visible screens only, independently of the job.
				TimelineView(.periodic(from: .now, by: 1)) { context in
					content(at: context.date)
				}
			} else {
				content(at: job.updatedAt)
			}
		}
		.font(.caption)
		.foregroundStyle(.secondary)
		.monospacedDigit()
	}

	private func content(at date: Date) -> some View {
		let (stageStart, estimate) = JobPaceStore.shared.timing(for: job)
		var state = job.publicState(activeCount: 1)
		state.estimate = estimate
		let elapsed = TaskWords.format("Elapsed %@", TaskWords.duration(date.timeIntervalSince(job.startedAt)))
		let stageElapsed = stageStart.map { TaskWords.format("Stage %@", TaskWords.duration(date.timeIntervalSince($0))) }
		let outdated = job.status == .running && state.isDisplayStale(at:date)
        let measurement = outdated ? TaskWords.text("Awaiting update") : (compact ? state.measurement : state.exactMeasurement)
		let speed = outdated ? nil : state.sampleSpeed
		let eta = outdated ? nil : state.sampleETA
		return VStack(alignment: .leading, spacing: 2) {
			if compact {
				Text(verbatim: [measurement, elapsed, speed, eta].compactMap { $0 }.joined(separator: " · "))
			} else {
				if let measurement {
                    if job.kind == .download, job.receivedPackageBytes != nil, let stage=TaskPhase(rawValue:job.stage),
                       stage != .downloading {
                        LabeledContent(TaskWords.text(stage.rawValue),value:measurement)
                    } else { Text(verbatim:measurement) }
                }
				Text(verbatim: [elapsed, stageElapsed].compactMap { $0 }.joined(separator: " · "))
				if let speed {
					Text(verbatim: [speed, eta].compactMap { $0 }.joined(separator: " · "))
				} else if job.status == .running {
					Text(verbatim: TaskWords.text("Stage estimate unavailable"))
				}
			}
		}
	}
}
