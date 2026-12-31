// Executable acceptance specification, not an alternate storage implementation.
// No access to user files, no persistent-store fallback and no Apple SDK required.
import Foundation

enum Failure { case protectedData, diskFull, migration }
enum Trigger { case launch, unlock, retryButton }
struct Startup {
    enum Phase {
        case closed
        case opening(Int)
        case unavailable(Failure)
        case ready
    }
    private(set) var phase = Phase.closed
    private var generation = 0
    var canUseLibrary: Bool { if case .ready = phase { return true }; return false }

    mutating func request(_ trigger: Trigger, protectedDataAvailable: Bool) -> Int? {
        guard protectedDataAvailable else {
            if case .closed = phase { phase = .unavailable(.protectedData) }
            return nil
        }
        switch (phase,trigger) {
        case (.closed,.launch),(.unavailable(.protectedData),.unlock),(.unavailable,.retryButton): break
        default: return nil
        }
        generation += 1; phase = .opening(generation); return generation
    }
    mutating func resolved(_ token: Int, failure: Failure?, expectedStoreAttached: Bool) {
        guard case let .opening(current) = phase, current == token else { return }
        if let failure { phase = .unavailable(failure) }
        else if expectedStoreAttached { phase = .ready }
        else { phase = .unavailable(.migration) }
    }
}

var locked = Startup()
precondition(locked.request(.launch, protectedDataAvailable:false) == nil && !locked.canUseLibrary)
let attempt = locked.request(.unlock, protectedDataAvailable:true)!
precondition(locked.request(.retryButton, protectedDataAvailable:true) == nil)
locked.resolved(attempt, failure:.diskFull, expectedStoreAttached:false)
precondition(!locked.canUseLibrary && locked.request(.unlock, protectedDataAvailable:true) == nil)
let retry = locked.request(.retryButton, protectedDataAvailable:true)!
locked.resolved(attempt,failure:nil,expectedStoreAttached:true)
precondition(!locked.canUseLibrary)
locked.resolved(retry, failure:nil, expectedStoreAttached:false)
precondition(!locked.canUseLibrary, "empty store list is not readiness")
let next = locked.request(.retryButton, protectedDataAvailable:true)!
locked.resolved(next, failure:nil, expectedStoreAttached:true)
precondition(locked.canUseLibrary && locked.request(.unlock, protectedDataAvailable:true) == nil)
var rejected = Startup()
let initial = rejected.request(.launch,protectedDataAvailable:true)!
rejected.resolved(initial,failure:.migration,expectedStoreAttached:false)
precondition(!rejected.canUseLibrary)
for _ in 0..<1000 { precondition(rejected.request(.unlock,protectedDataAvailable:true) == nil) }
print("PASS (SPEC ONLY): locked launch, exact-store attachment, single flight, stale completion, disk-full/manual retry, no migration retry loop")
