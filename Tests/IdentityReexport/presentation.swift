import Foundation

@main struct IdentityPresentationControl {
    static func main() {
        var flow = IdentityImportPresentation()
        precondition(flow.begin() == nil && !flow.saving && !flow.canCancel && !flow.requestCancel())
        flow.appear()
        precondition(flow.canCancel && flow.requestCancel())
        precondition(!flow.requestCancel() && flow.begin() == nil)
        flow.appear()
        let first = flow.begin()!
        precondition(flow.saving && !flow.canCancel && !flow.requestCancel() && flow.begin() == nil)
        precondition(!flow.finish(UUID()) && flow.saving)
        precondition(flow.finish(first) && !flow.saving && flow.canCancel)
        let late = flow.begin()!
        flow.disappear(); flow.appear()
        precondition(!flow.finish(late) && !flow.saving)
        let second = flow.begin()!
        precondition(!flow.finish(first) && flow.saving)
        precondition(flow.finish(second) && !flow.saving)
        let dismissed = flow.begin()!
        flow.disappear()
        precondition(!flow.finish(dismissed) && !flow.saving)
        print("PASS: single cancel/save admission, no cancel while saving, retry in place, no stale alert or dismissal")
    }
}
