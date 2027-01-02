import Foundation
@main struct PickerOnceCheck {
    static func main() {
        var m = LibrarySelectionOnce<Int>()
        precondition(!m.finish(1) && m.begin(1))
        precondition(!m.begin(2) && !m.finish(2) && m.finish(1) && !m.finish(1))
        precondition(m.begin(2) && !m.finish(1) && m.finish(2))
        // Multiple independent cancel/select/reopen rounds must not leak state.
        for i in 3..<10003 {
            precondition(m.begin(i) && !m.begin(i) && !m.finish(i-1))
            precondition(m.finish(i) && !m.finish(i))
        }
        print("PASS stale, duplicate, concurrent and 10000 repeated requests")
    }
}
