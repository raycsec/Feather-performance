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
    @discardableResult
    func stopWithError(_ id: UUID, _ error: Error, description _: String = "") -> JobIssue {
        let reason = DiagnosticReason.failure(error)
        let captured = issue(id, reason: reason)
        // A paired proxy failure during installation is not proof that signature
        // verification failed; distinguish it from an explicitly rejected system request.
        var result = captured.reason == .workerFailed && captured.phase == .installing
            ? JobIssue(id: id, phase: captured.phase, reason: .deviceInstallFailure) : captured
        if let signer = error as? ReviewedSignerFailure, result.reason == signer.diagnosticReason { result.signer = signer }
        // A worker unwinding after Stop/expiration is not a user revocation of the
        // dormant receipt. Only an explicit Cancel action may revoke that checkpoint.
        let local=DiagnosticLocal(error:error)
        if let whereRead=local.archiveRead, result.reason==reason { result.archiveRead=whereRead;result.archiveMember=local.relativePath }
        if reason == .userCancelled { cancelRunning(id) }
        else { fail(id, message: result.reason.summary, reason: result.reason, local: local) }
        return result
    }
}
