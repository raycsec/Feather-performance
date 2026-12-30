// Short-lived measurements only. No timer drives the worker; no sample is persisted,
// interpolated into progress, or carried between jobs/stages.
import Foundation

typealias JobPace = PublicTaskEstimate

struct JobPaceWindow {
	private struct Sample {
		let instant: TimeInterval
		let count: Int64
	}

	private(set) var stage: String
	private(set) var stageStartedAt: Date
	private var unit: JobUnit
	private var total: Int64?
	private var lastObservedCount: Int64?
	private var samples: [Sample] = []

	init(job: JobRecord) {
		stage = job.stage
		stageStartedAt = job.updatedAt
		unit = job.unit
		total = job.total
	}

	mutating func record(_ job: JobRecord, at now: TimeInterval) {
		if stage != job.stage {
			stageStartedAt = job.updatedAt
			stage = job.stage
			lastObservedCount = nil; samples.removeAll(keepingCapacity: true)
		}
		if unit != job.unit || total != job.total {
			unit = job.unit; total = job.total
			lastObservedCount = nil; samples.removeAll(keepingCapacity: true)
		}
		guard job.status == .running, job.fraction != nil, let count = job.current else {
			lastObservedCount = nil; samples.removeAll(keepingCapacity: true)
			return
		}

		guard count != lastObservedCount else { return } // Another job's publication isn't a sample.
		lastObservedCount = count
		if let last = samples.last {
			let elapsed = now - last.instant
			if count < last.count || elapsed > 6 || elapsed < 0 {
				samples.removeAll(keepingCapacity: true)
			} else if elapsed < 0.75 {
				return
			}
		}
		samples.removeAll { now - $0.instant > 12 }
		if samples.count == 12 { samples.removeFirst() }
		samples.append(Sample(instant: now, count: count))
	}

	func estimate(for job: JobRecord, at now: TimeInterval) -> JobPace? {
		guard job.status == .running, job.fraction != nil, stage == job.stage, total == job.total, unit == job.unit,
			let count = job.current, let total, count < total,
			samples.count >= 4, let first = samples.first, let last = samples.last,
			last.instant - first.instant >= 3, now - last.instant >= 0, now - last.instant < 5
		else { return nil }

		let rates = zip(samples, samples.dropFirst()).map { lhs, rhs in
			Double(rhs.count - lhs.count) / (rhs.instant - lhs.instant)
		}
		// Bursty entry/byte callbacks are not a forecast. Withhold both numbers
		// unless multiple recent, independent intervals agree reasonably well.
		guard let low = rates.min(), let high = rates.max(), low > 0, high <= low * 2 else { return nil }
		let rate = Double(last.count - first.count) / (last.instant - first.instant)
		let remaining = Double(total - count) / rate
		guard rate.isFinite, remaining.isFinite else { return nil }
		// Publish a phase ETA, never a forecast for subsequent signing/installation stages.
		return JobPace(unitsPerSecond: rate, remainingSeconds: remaining)
	}
}
