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
    func decide(_ accept:Bool, for id:UUID) {
        guard visible?.id == id else { return }
        decide(accept)
    }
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

/// State of the *presenter*, not authority to sign. A requested recheck can only
/// be delivered after both UIKit's original sheet and the original worker are
/// gone; no callback or retry inherits the prior signing decision.
struct SigningReviewIdentity: Equatable {
    let recordURI: URL
    let material: String
}

struct ReviewRestartState {
    enum Action: Equatable { case checkAgain, chooseAnotherIdentity, restoreCredential }
    struct Request: Equatable {
        let id: UUID
        let action: Action
        let identity: SigningReviewIdentity?
    }
    private(set) var attempt: UUID?
    private(set) var sheet: UUID?
    private(set) var delivery: Request?
    private var identity: SigningReviewIdentity?
    private var requested: Action?
    private var finished = false
    private var active = true

    var recoveryRequested:Bool { requested != nil }
    var canBegin: Bool { active && attempt == nil && sheet == nil && delivery == nil }
    mutating func appeared() { active = true }
    mutating func left() { self = Self(); active = false }
    mutating func begin(identity: SigningReviewIdentity?) -> UUID? {
        guard canBegin else { return nil }
        let id=UUID(); attempt=id; self.identity=identity; return id
    }
    mutating func present(_ id: UUID, for generation: UUID) -> Bool {
        guard active, generation == attempt, sheet == nil, !finished else { return false }
        sheet=id; return true
    }
    mutating func request(_ action:Action, report:UUID) -> Bool {
        guard active, sheet == report, !finished, requested == nil else { return false }
        requested=action; return true
    }
    mutating func discardRecovery(for generation:UUID) {
        if generation == attempt { requested=nil }
    }
    mutating func dismissed(_ id: UUID) {
        guard sheet == id else { return }
        sheet=nil; settle()
    }
    mutating func ended(_ id: UUID, wasCancellation: Bool) {
        guard active, attempt == id, !finished else { return }
        finished=true
        if !wasCancellation { requested=nil }
        settle()
    }
    private mutating func settle() {
        guard finished, sheet == nil, let id=attempt else { return }
        if let requested { delivery = Request(id:id,action:requested,identity:identity) }
        attempt=nil; identity=nil; requested=nil; finished=false
    }
    mutating func take(_ request: Request, selected:SigningReviewIdentity?) -> Action? {
        guard active, delivery == request else { return nil }
        delivery=nil
        // A reordered/deleted selection must not send a second attempt with a
        // different identity merely because it happens to occupy the same row.
        guard request.action == .chooseAnotherIdentity || (selected != nil && selected == request.identity) else { return .chooseAnotherIdentity }
        return request.action
    }
}


/// Editing rule only, never an authorization or Keychain decision. No password
/// or derivative is persisted in this state model.
enum ReviewPasswordEntry {
    static func permitsSubmit(fieldEmpty:Bool, choseEmpty:Bool, active:Bool, inFlight:Bool) -> Bool {
        active && !inFlight && (choseEmpty ? fieldEmpty : !fieldEmpty)
    }
}
