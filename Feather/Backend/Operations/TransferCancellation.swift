import Foundation

/// Bridges system expiry/user cancellation on MainActor to synchronous file callbacks.
final class TransferCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func check() throws { if isCancelled || Task.isCancelled { throw CancellationError() } }
}

extension JobCenter {
    func stopWithError(_ id: UUID, _ error: Error, description: String) {
        if error is CancellationError { cancel(id) } else { fail(id, message: NSLocalizedString(description, comment: ""), reason: .failure(error)) }
    }
}
