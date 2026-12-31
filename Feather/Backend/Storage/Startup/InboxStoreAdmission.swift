// A system grant may arrive during asynchronous opening. Wait only for this
// attempt, for at most eight seconds of elapsed time. Not a grant or a retry.
struct InboxStoreAdmission {
    enum Action: Equatable {
        case ignore, reject, admit
        case awaitOpen(ContinuousClock.Instant)
    }
    private var limit: ContinuousClock.Instant?
    mutating func opened(at now: ContinuousClock.Instant) { limit = now.advanced(by: .seconds(8)) }
    mutating func closed() { limit = nil }
    mutating func observe(_ phase: LibraryOpenGate.Phase, protected: Bool, at now: ContinuousClock.Instant) -> Action {
        guard let deadline = limit else { return .ignore }
        guard protected, now < deadline else { limit = nil; return .reject }
        switch phase {
        case .closed, .opening: return .awaitOpen(deadline)
        case .ready: limit = nil; return .admit
        case .unavailable: limit = nil; return .reject
        }
    }
}
