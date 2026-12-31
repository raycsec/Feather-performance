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
		guard job.status == .running, let count = job.current, count >= 0,
			(job.total == nil && job.unit != .percent || job.fraction != nil) else {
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
		guard job.status == .running, stage == job.stage, total == job.total, unit == job.unit,
			let count = job.current, count >= 0, (total.map { count < $0 } ?? (unit != .percent)),
			samples.count >= 4, let first = samples.first, let last = samples.last,
			last.instant - first.instant >= 3, now - last.instant >= 0, now - last.instant < 5
		else { return nil }

        // Avoid constructing an intermediate array on every visible row/tick.
        var slow = Double.infinity, fast = 0.0, previous = first
        for next in samples.dropFirst() {
            let rate = Double(next.count - previous.count) / (next.instant - previous.instant)
            guard rate.isFinite, rate > 0 else { return nil }
            slow = min(slow, rate); fast = max(fast, rate)
            previous = next
        }
        guard fast <= slow * 2 else { return nil }
        let rate = Double(last.count - first.count) / (last.instant - first.instant)
        guard rate.isFinite, rate > 0 else { return nil }
        let remaining = total.map { Double($0 - count) / rate }
        guard remaining?.isFinite != false else { return nil }
        return JobPace(unitsPerSecond: rate, remainingSeconds: remaining)
	}
}
