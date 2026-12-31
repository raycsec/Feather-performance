// Presentation-only guard. It never owns a file, password, key or database row.
import Foundation

struct IdentityImportPresentation {
    private var presentation = UUID()
    private var visible = false
    private var operation: UUID?
    private var operationPresentation: UUID?

    var saving: Bool { operation != nil }
    var canCancel: Bool { visible && !saving }

    // Close at most once. A stale/reentrant button action must not dismiss
    // while a save owns this presentation or start another save after closing.
    mutating func requestCancel() -> Bool {
        guard canCancel else { return false }
        visible = false
        return true
    }


    mutating func appear() {
        if !visible { presentation = UUID(); visible = true }
    }
    mutating func disappear() { visible = false }

    mutating func begin() -> UUID? {
        guard visible, operation == nil else { return nil }
        let token = UUID()
        operation = token; operationPresentation = presentation
        return token
    }

    // The user's already-authorized database save may finish after dismissal.
    // A different presentation must not show its alert or dismiss the new screen.
    mutating func finish(_ token: UUID) -> Bool {
        guard operation == token else { return false }
        defer { operation = nil; operationPresentation = nil }
        return visible && operationPresentation == presentation
    }
}
