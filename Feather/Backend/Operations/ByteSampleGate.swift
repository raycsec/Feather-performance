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
