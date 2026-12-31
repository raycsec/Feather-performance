import Foundation

enum IdentityProbeReviewError:Error { case fixture, membership, independentEmpty, trustAdvisory }
// Run on both platforms. On the simulator both passphrases come from the real Keychain
// after the probe process has been replaced. Neither credential is applied to a different identity.
func reviewFixture(_ input:URL,full:String,empty:String)throws->[String:Bool] {
    guard !full.isEmpty,empty.isEmpty else {throw IdentityProbeReviewError.fixture}
    let ok=input.appendingPathComponent("member.cms"), foreign=input.appendingPathComponent("other.cms")
    let keyed=input.appendingPathComponent("selected.p12"), zero=input.appendingPathComponent("empty.p12")
    let expected=try String(contentsOf:input.appendingPathComponent("public-leaf-sha256"),encoding:.utf8)
    let matched=PublicSigningInputs.inspect(ok,key:keyed,credential:.available(full))
    let mismatch=PublicSigningInputs.inspect(foreign,key:keyed,credential:.available(full))
    guard matched.identity?.sha256==expected && matched.allowed?.contains(expected)==true && matched.summary().permitsConfirmation,
          mismatch.identity?.sha256==expected && mismatch.allowed?.contains(expected)==false && !mismatch.summary().permitsConfirmation
          else { throw IdentityProbeReviewError.membership }
    let noPass=PublicSigningInputs.inspect(ok,key:zero,credential:.available(empty))
    let missing=PublicSigningInputs.inspect(ok,key:zero,credential:.unavailable(.secretMissing))
    guard noPass.identity?.sha256==expected && noPass.summary().permitsConfirmation,
          missing.identity==nil && missing.identityProblem == .secretMissing && !missing.summary().permitsConfirmation
          else {throw IdentityProbeReviewError.independentEmpty}
    guard let offline=matched.summary().checks.first(where:{$0.label=="Trust and revocation"}),
          offline.verdict == .unknown && !offline.preventsSigning else {throw IdentityProbeReviewError.trustAdvisory}
    return ["selectedLeafAndProfileMember":true,"nonmemberCannotConfirm":true,
            "explicitEmptyIdentityEligible":true,"missingCannotClaimEmptyIdentity":true,"offlineAdvisoryDidNotBlock":true]
}
