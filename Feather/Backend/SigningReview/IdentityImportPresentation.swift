// Presentation-only guard. It never owns a file, password, key or database row.
import Foundation

struct IdentityImportPresentation {
    private var presentation = UUID()
    private var visible = false
    private var operation: UUID?
    private var operationPresentation: UUID?

    var saving: Bool { operation != nil }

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
