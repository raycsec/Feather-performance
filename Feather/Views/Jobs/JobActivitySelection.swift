// Presentation only: this policy never schedules work or grants background time.
import Foundation

struct JobActivitySelection {
    enum Choice {
        case idle
        case wait(TimeInterval)
        case show(JobRecord, Int)
    }

    private var pendingID: UUID?
    private var firstRequestedAt: TimeInterval?
    // A successfully submitted .fail request often delivers immediately. Allow
    // that handoff first; do not suppress our presentation indefinitely for a
    // request that has not supplied a usable system task.
    static let handoffGrace: TimeInterval = 1

    mutating func select(_ jobs: [JobRecord], modes: [UUID: JobExecutionMode], primary: UUID?,
                         ownsActivity: Bool, now: TimeInterval, canOwn: (JobRecord) -> Bool = { _ in true }) -> Choice {
        var oldest: JobRecord?, current: JobRecord?
        var active = 0
        for job in jobs where job.status == .running && modes[job.id] != .continued {
            active += 1
            guard canOwn(job) else { continue }
            oldest = job  // ledger order: newest first
            if job.id == primary { current = job }
        }
        guard let job = current ?? oldest else { clear(); return .idle }
        if !ownsActivity && modes[job.id] == .requested {
            if pendingID != job.id {
                pendingID = job.id; firstRequestedAt = now
            }
            let left = Self.handoffGrace - max(0, now - (firstRequestedAt ?? now))
            if left > 0 { return .wait(left) }
        } else { clear() }
        return .show(job, active)
    }

    private mutating func clear() { pendingID = nil; firstRequestedAt = nil }
}
