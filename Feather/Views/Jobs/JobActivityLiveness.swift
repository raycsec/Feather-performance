#if os(iOS) && canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit

// An OS presentation is not evidence that the worker is running. This is
// only the first gate, before the private attempt and daemon checks.
@available(iOS 16.1, *)
enum JobActivityLiveness {
    static func isPresented(_ state: ActivityState) -> Bool {
        if state == .active { return true }
        // 16.1 has ActivityState, but neither stale content nor its enum case.
        if #available(iOS 16.2, *) { return state == .stale }
        return false
    }
}
#endif
