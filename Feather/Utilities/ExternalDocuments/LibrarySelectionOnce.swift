// Separates a genuine selection from stale, duplicate and cancelled controller callbacks.
struct LibrarySelectionOnce<ID: Equatable> {
    private var current: ID?
    mutating func begin(_ id: ID) -> Bool {
        guard current == nil else { return false }
        current = id; return true
    }
    mutating func finish(_ id: ID) -> Bool {
        guard current == id else { return false }
        current = nil; return true
    }
}
