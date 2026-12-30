import Foundation

/// Memory-only per-sheet confirmation. Closing or losing the view can never imply consent.
@MainActor final class SigningConsent {
    private var available = true
    private var pending: CheckedContinuation<Bool,Never>?
    private var visible: SignatureReview?
    private var publish: ((SignatureReview?) -> Void)?
    private var watchdog: Task<Void,Never>?
    func appeared() { available = true }
    func left() { available = false; decide(false) }
    func decide(_ accept: Bool) {
        let ok = visible?.permitsConfirmation == true
        let completion=pending, notify=publish
        pending=nil; visible=nil; publish=nil; watchdog?.cancel(); watchdog=nil
        notify?(nil); completion?.resume(returning:accept && ok)
    }
    func ask(_ report: SignatureReview, cancelled: @escaping @Sendable () -> Bool,
             publish: @escaping (SignatureReview?) -> Void) async -> Bool {
        guard available, pending == nil, !cancelled(), !Task.isCancelled else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { completion in
                pending=completion; visible=report; self.publish=publish; publish(report)
                guard visible?.id == report.id else { return }
                let deadline=ProcessInfo.processInfo.systemUptime+300
                // User decisions are immediate. The pre-existing native cancellation
                // signal is synchronous, so check that separately at a low rate.
                watchdog=Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds:1_000_000_000) } catch { return }
                        if cancelled() || ProcessInfo.processInfo.systemUptime >= deadline {
                            if self?.visible?.id == report.id { self?.decide(false) }
                            return
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in if self?.visible?.id == report.id { self?.decide(false) } }
        }
    }
}
