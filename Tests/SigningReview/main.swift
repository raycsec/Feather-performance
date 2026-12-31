import Foundation

/// Only caller-owned fixture stages; do not log localizedDescription, URLs or input bytes.
func reviewTrace(_ stage:String) {
    FileHandle.standardError.write(Data(("SIGNING_REVIEW "+stage+"\n").utf8))
}
@MainActor func runReviewSuite() async throws {
reviewTrace("input-inspection")
let t=URL(fileURLWithPath:CommandLine.arguments[1]), key=t.appendingPathComponent("local.p12")
func input(_ n:String) -> ReviewInputs {
    PublicSigningInputs.inspect(t.appendingPathComponent(n+".mobileprovision"),key:key,password:"")
}
for (file,kind) in [("Selected.pem",1),("Selected.der",1),("pub.pem",2),("pub.der",2),("local.p12",3),("Selected.key",0),("live.mobileprovision",0)] {
    let data=try Data(contentsOf:t.appendingPathComponent(file))
    precondition(PublicSigningInputs.publicContainerKind(data)==kind)
    precondition(PublicSigningInputs.publicContainerKind(data+Data([23,42]))==0)
}
let a=input("live"); let summary=a.summary()
precondition(!a.preliminary(savedFlag:true,storedExpired:false).permitsConfirmation && !a.preliminary(savedFlag:false,storedExpired:true).permitsConfirmation)
precondition(!summary.blocked && summary.kind=="Development (declared)" && summary.devices==1)
precondition(summary.leaf?.subject.contains("Fixture Selected")==true && summary.leaf?.issuer.contains("Fixture Selected")==true)
let reference=try String(contentsOf:t.appendingPathComponent("expected-sha256"),encoding:.utf8)
precondition(summary.leaf?.sha256==reference)
precondition(summary.leaf?.sha256.count==64 && summary.leaf?.serial.isEmpty==false)
precondition(summary.checks.first(where:{$0.label=="Authorized certificate"})?.verdict == .matches)
precondition(input("expired").summary().blocked && input("mismatch").summary().blocked)
precondition(a.summary(now: Date.distantFuture).checks.first(where:{$0.label=="Certificate dates"})?.verdict == .blocked)
var simulated = a.profile!
simulated["ProvisionsAllDevices"] = true; simulated.removeValue(forKey:"ProvisionedDevices")
func simulatedSummary() -> SignatureReview { ReviewInputs(profile:simulated,identity:a.identity,allowed:a.allowed).summary() }
precondition(simulatedSummary().kind=="In-house distribution (declared)")
simulated.removeValue(forKey:"ProvisionsAllDevices"); var distribution=a.grants!; distribution["get-task-allow"]=false; simulated["Entitlements"]=distribution
precondition(simulatedSummary().kind=="App Store distribution (inferred)")
simulated["ProvisionedDevices"]=["x","x","y"]
precondition(simulatedSummary().kind=="Ad Hoc distribution (declared)" && simulatedSummary().devices==2)
simulated.removeValue(forKey:"Entitlements")
precondition(!simulatedSummary().permitsConfirmation)
precondition(!ReviewInputs(profile:a.profile,identity:a.identity,allowed:nil).summary().permitsConfirmation)
var noDates=a.profile!;noDates.removeValue(forKey:"ExpirationDate")
precondition(!ReviewInputs(profile:noDates,identity:a.identity,allowed:a.allowed).summary().permitsConfirmation)
reviewTrace("container-negative-cases")
let short=Data([1,2,3]), bad=t.appendingPathComponent("bad");try short.write(to:bad)
precondition(PublicSigningInputs.profilePayload(bad)==nil && PublicSigningInputs.profilePayload(t.appendingPathComponent("live.plist"))==nil)
let cms=t.appendingPathComponent("live.mobileprovision"); try (Data(contentsOf:cms)+short).write(to:bad)
precondition(PublicSigningInputs.profilePayload(bad)==nil)
// Concrete old app/team replacements are not missing capabilities. Malformed
// or structurally unknown old values cannot silently acquire that exemption.
let moved=a.target(0,id:"org.fixture.app",evidence:.xml(["application-identifier":"OLDTEAM01.org.other.app","com.apple.developer.team-identifier":"OLDTEAM01"]))
precondition(!moved.checks.contains { $0.preventsSigning })
let malformedIdentity=a.target(0,id:"org.fixture.app",evidence:.xml(["application-identifier":7]))
precondition(malformedIdentity.checks.contains { $0.requiresExternalEntitlementReview })

reviewTrace("signed-fixture-inventory")
let root=t.appendingPathComponent("Own.app")
let report=try ReviewTargets.review(app:root,inputs:a,cancelled:{false})
precondition(report.targets.count==2 && report.blocked)
precondition(report.targets[0].checks.allSatisfy {$0.verdict != .blocked})
let ext=report.targets[1]
precondition(ext.bundleID=="org.alien.widget" && ext.checks.first(where:{$0.label=="Target App ID"})?.verdict == .blocked)
precondition(ext.checks.first(where:{$0.label=="com.apple.security.application-groups"})?.verdict == .blocked)
let unk=ext.checks.first(where:{$0.label=="test.unknown"})
precondition(unk?.verdict == .unknown && unk?.actual == nil)
precondition(ReviewClaims.compare("get-task-allow",request:NSNumber(value:7),grants:a.grants) == .unknown)
precondition(ReviewClaims.pattern("P*X","PREFIX",allowStar:true) == .unknown)
precondition(ReviewClaims.compare("keychain-access-groups",request:["PREFIX1234ok"],grants:a.grants) == .blocked)
try short.write(to:root.appendingPathComponent("Shape"))
let unsupported=try ReviewTargets.review(app:root,inputs:a,cancelled:{false})
precondition(unsupported.targets[0].checks.contains {$0.label=="Original entitlements" && $0.verdict == .blocked})
print("PASS: offline synthetic CMS + actual selected P12 leaf, times, wrong profile, independent extension claims, wildcard/unknown/private and malformed inputs")

@MainActor func testConsent(_ good:SignatureReview,_ bad:SignatureReview) async {
    let gate=SigningConsent()
    for (kind,expected) in [("accept", true),("deny",false),("blocked",false),("cancel",false),("dismiss",false)] {
        var shown=false
        gate.appeared()
        let waiting=Task { @MainActor in
            await gate.ask(kind=="blocked" ? bad:good,cancelled:{false}) { shown = $0 != nil }
        }
        while !shown { await Task.yield() }
        if kind=="dismiss" { gate.left() }
        else if kind=="cancel" { waiting.cancel() }
        else { gate.decide(kind != "deny") }
        let answer=await waiting.value
        precondition(answer==expected && !shown)
    }
    let denied=await gate.ask(good,cancelled:{false}) { _ in preconditionFailure("orphan review") }
    precondition(!denied)
}
try freshFileFixtures(t)
reviewTrace("credential-evidence")
try identityProblemFixtures(t)
reviewTrace("explicit-missing-credential-recovery")
try credentialRecoveryFixtures(t)
reviewTrace("typed-recovery-controls")
try await exerciseReviewRecovery(t)
reviewTrace("profile-matrix")
try await runProfileMatrix(t, consent:testConsent)
await testConsent(summary, report)
print("PASS: only explicit confirmation of an eligible report proceeds; incompatible, declined, cancelled and abandoned work does not.")
reviewTrace("concurrent-confirmations")
try await concurrentReviewFixture(t, summary)
}
do { try await runReviewSuite() }
catch {
    let e=error as NSError
    let domain = [NSCocoaErrorDomain,NSPOSIXErrorDomain].contains(e.domain) ? e.domain : "other"
    reviewTrace("failed domain=\(domain) code=\(e.code); see preceding fixture stage")
    exit(1)
}
