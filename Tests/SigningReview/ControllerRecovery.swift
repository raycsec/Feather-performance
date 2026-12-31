import Foundation

/// Host-only test; no signing or installation. The same presenter and credential
/// inspection/consent types used by both app routes run on @MainActor.
@MainActor func exerciseReviewRecovery(_ work: URL) async throws {
    let credential=SigningReviewIdentity(recordURI:URL(fileURLWithPath:"/fixture/first"),material:"same-synthetic-material")
    let wrong=SigningReviewIdentity(recordURI:URL(fileURLWithPath:"/fixture/second"),material:credential.material)
    for workerFirst in [false,true] {
        for action in [ReviewRestartState.Action.checkAgain,.chooseAnotherIdentity,.restoreCredential] {
            var gate=ReviewRestartState()
            let generation=gate.begin(identity:credential)!, report=UUID()
            precondition(!gate.canBegin && gate.present(report,for:generation))
            precondition(!gate.request(action,report:UUID()) && gate.request(action,report:report))
            precondition(!gate.request(.checkAgain,report:report) && gate.recoveryRequested)
            if workerFirst {
                gate.ended(generation,wasCancellation:true)
                precondition(gate.delivery == nil && !gate.canBegin)
                gate.dismissed(report)
            } else {
                gate.dismissed(report)
                precondition(gate.delivery == nil && !gate.canBegin)
                gate.ended(generation,wasCancellation:true)
            }
            let ready=gate.delivery!
            precondition(!gate.canBegin && gate.take(ready,selected:credential)==action)
            precondition(gate.take(ready,selected:credential)==nil && gate.canBegin)
        }
    }
    for mode in ["left","failure","external-stop","replacement","missing"] {
        var gate=ReviewRestartState()
        let generation=gate.begin(identity:credential)!, report=UUID()
        precondition(gate.present(report,for:generation) && gate.request(.checkAgain,report:report))
        if mode=="left" { gate.left() }
        if mode=="external-stop" { gate.discardRecovery(for:generation) }
        gate.dismissed(report);gate.ended(generation,wasCancellation:mode != "failure")
        if mode=="replacement" || mode=="missing" {
            let request=gate.delivery!
            precondition(gate.take(request,selected:mode=="missing" ? nil:wrong) == .chooseAnotherIdentity)
        } else { precondition(gate.delivery==nil); if mode=="left" {precondition(!gate.canBegin);gate.appeared()} }
        precondition(gate.canBegin)
    }
    // Merely displaying an empty SecureField never authorizes submitting "".
    for empty in [true,false] { for chose in [true,false] { for active in [true,false] { for busy in [true,false] {
        precondition(ReviewPasswordEntry.permitsSubmit(fieldEmpty:empty,choseEmpty:chose,active:active,inFlight:busy)
                     == (active && !busy && chose == empty))
    }}}}
    var repair=ReviewRestartState()
    let original=repair.begin(identity:credential)!, shown=UUID()
    precondition(repair.present(shown,for:original) && repair.request(.restoreCredential,report:shown))
    repair.ended(original,wasCancellation:true); repair.dismissed(shown)
    let offered=repair.delivery!
    precondition(repair.take(offered,selected:wrong) == .chooseAnotherIdentity)
    // A fresh check, even after a repair, is not a previous consent.
    // A retry must re-read the same named credential and re-present a *new*
    // decision. Start with malformed private synthetic bytes; replace ONLY
    // this test's uncommitted copy with the good identity between attempts.
    let source=work.appendingPathComponent("local.p12"), profile=work.appendingPathComponent("live.mobileprovision")
    let working=work.appendingPathComponent("private-recheck.p12")
    try Data([1,2,3]).write(to:working,options:.withoutOverwriting)
    func inspect()->SignatureReview {
        PublicSigningInputs.inspect(profile,key:working,credential:.available("")).summary()
    }
    let bad=inspect()
    precondition(!bad.permitsConfirmation && bad.checks.contains { $0.label=="Certificate dates" && $0.preventsSigning })
    precondition(!bad.checks.contains { $0.label=="Trust and revocation" && $0.preventsSigning })
    let consent=SigningConsent()
    func wait(_ r:SignatureReview) async -> (Task<Bool,Never>,UUID) {
        var shown: UUID?
        let pending=Task { @MainActor in await consent.ask(r,cancelled:{false}) { shown=$0?.id } }
        let deadline=ProcessInfo.processInfo.systemUptime+4
        while shown==nil { precondition(ProcessInfo.processInfo.systemUptime < deadline); await Task.yield() }
        return (pending,shown!)
    }
    let (first,oldID)=await wait(bad)
    consent.decide(false,for:oldID)
    let refused=await first.value; precondition(!refused)
    try Data(contentsOf:source).write(to:working,options:.atomic)
    let good=inspect()
    precondition(good.permitsConfirmation && good.id != oldID)
    let (second,currentID)=await wait(good)
    // A late "Cancel" or "Confirm" from the previous sheet must do nothing.
    consent.decide(false,for:oldID); consent.decide(true,for:oldID)
    consent.decide(false,for:currentID)
    let decision=await second.value; precondition(!decision)
    let (third,lastID)=await wait(inspect())
    consent.decide(true,for:oldID); consent.decide(true,for:lastID)
    let explicit=await third.value; precondition(explicit)
    print("PASS: blocked identity, two cleanup/dismiss orderings, explicit reread, selection changes, late decisions and optional offline status; no sign operation")
}
