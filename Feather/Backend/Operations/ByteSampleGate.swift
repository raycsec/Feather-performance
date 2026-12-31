// Bridges synchronous native byte-count callbacks to the UI without queuing one
// Task per chunk. The owner must finish the gate before moving to another phase.
import Foundation

final class ByteSampleGate: @unchecked Sendable {
    typealias Sample = @Sendable (Int64, Int64) -> Void
    private let deliver: @MainActor @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var latest: (Int64, Int64)?
    private var scheduled = false
    private var closed = false

    init(deliver: @escaping @MainActor @Sendable (Int64, Int64) -> Void) { self.deliver = deliver }

    func offer(_ done: Int64, _ total: Int64) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        latest = (done, total)
        let shouldSchedule = !scheduled
        scheduled = true
        lock.unlock()
        if shouldSchedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(125)) { [weak self] in
                self?.drain(closing: false)
            }
        }
    }

    /// Drain the real last measurement synchronously on the actor that publishes the next phase.
    /// Producer callbacks racing after closure cannot revive a stale stage.
    @MainActor func finish() { drain(closing: true) }
    @MainActor private func drain(closing: Bool) {
        lock.lock()
        if closing { closed = true }
        let sample = latest
        latest = nil
        scheduled = false
        lock.unlock()
        if let (done, total) = sample { deliver(done, total) }
    }
}

/// One mailbox entry per live URLSession task, never one main-queue closure per
/// byte callback. Only the serial delegate creates offers / takes event barriers;
/// the timed main-actor consumer may drain concurrently. A barrier does not disarm
/// an already outstanding timer. Generation authorization stays in DownloadManager.
final class DownloadProgressMailbox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [Int: Value] = [:]
    private var timerArmed = false
    private var cycleSignalled = false

    /// The event marker and visual timer are independent. A second background
    /// event cycle can begin before a previous (now empty) timer expires.
    func offer(_ value: Value, for taskID: Int) -> (signal: Bool, arm: Bool) {
        lock.lock(); defer { lock.unlock() }
        pending[taskID] = value
        let action = (!cycleSignalled, !timerArmed)
        timerArmed = true; cycleSignalled = true
        return action
    }

    /// Last factual counters for a task, captured on the delegate queue before
    /// enqueueing its terminal callback. Later timers cannot replay those bytes.
    func take(_ taskID: Int) -> Value? {
        lock.lock(); defer { lock.unlock() }
        return pending.removeValue(forKey: taskID)
    }

    func takeTimer() -> [Value] {
        lock.lock(); defer { lock.unlock() }
        timerArmed = false
        let batch = Array(pending.values)
        pending.removeAll(keepingCapacity: true)
        return batch
    }

    func finishEventCycle() -> [Value] {
        lock.lock(); defer { lock.unlock() }
        cycleSignalled = false
        let batch = Array(pending.values)
        pending.removeAll(keepingCapacity: true)
        return batch
    }
}
