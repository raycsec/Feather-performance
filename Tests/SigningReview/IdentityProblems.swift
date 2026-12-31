import Foundation

/// Every input is generated in the temporary test directory; no device credentials or network.
func identityProblemFixtures(_ t:URL)throws {
    let pair=t.appendingPathComponent("chain.p12"), normal=t.appendingPathComponent("chain-match.mobileprovision")
    func inspect(_ cred:ReviewCredential, _ profile:URL?=nil, _ key:URL?=nil)->ReviewInputs {
        PublicSigningInputs.inspect(profile ?? normal,key:key ?? pair,credential:cred)
    }
    let expected="fixture-known-value", good=inspect(.available("fixture-known-value"))
    precondition(good.identityProblem==nil && good.identity?.subject.contains("Fixture Leaf")==true)
    precondition(good.allowed?.count==2 && good.allowed?.contains(good.identity!.sha256)==true && good.summary().permitsConfirmation)
    let caOnly=inspect(.available(expected),t.appendingPathComponent("chain-ca-only.mobileprovision"))
    precondition(caOnly.identity != nil && !caOnly.summary().permitsConfirmation)
    precondition(caOnly.summary().checks.contains{$0.label=="Authorized certificate" && $0.verdict == .blocked})
    let corruptList=inspect(.available(expected),t.appendingPathComponent("chain-bad-list.mobileprovision"))
    precondition(corruptList.allowed==nil && !corruptList.summary().permitsConfirmation)
    let expectedErrors:[(ReviewCredential,URL,SigningIdentityProblem)]=[
        (.unavailable(.protectedDataUnavailable),pair,.protectedDataUnavailable),
        (.unavailable(.secretMissing),pair,.secretMissing),
        (.unavailable(.keychainInteraction(-25308)),pair,.keychainInteraction(-25308)),
        (.unavailable(.keychainDenied(-34018)),pair,.keychainDenied(-34018)),
        (.unavailable(.legacyConflict),pair,.legacyConflict),
        (.available("intentionally-not-the-fixture-value"),pair,.passwordOrIntegrity),
        (.available(expected+"\0truncated"),pair,.savedCredentialUnreadable),
        (.available(expected),t.appendingPathComponent("leaf-only.p12"),.incompleteIdentity),
        (.available(expected),t.appendingPathComponent("Selected.der"),.invalidContainer),
        (.available(expected),t.appendingPathComponent("absent.p12"),.fileUnavailable)
    ]
    for (value,file,wanted) in expectedErrors {
        let r=inspect(value,nil,file), report=r.summary()
        precondition(r.identityProblem==wanted && r.identity==nil && !report.permitsConfirmation)
        precondition(report.checks.contains { $0.label=="Certificate dates" && $0.note==wanted.explanation && $0.preventsSigning })
        precondition(report.checks.first { $0.label=="Trust and revocation" }?.preventsSigning==false)
        if wanted != .protectedDataUnavailable { precondition(!wanted.explanation.lowercased().contains("unlock")) }
        precondition(ReviewedSigningMaterial(r)==nil) // no native signing authorization was formed
    }
    let empty=PublicSigningInputs.inspect(t.appendingPathComponent("live.mobileprovision"),key:t.appendingPathComponent("local.p12"),credential:.available(""))
    precondition(empty.summary().permitsConfirmation)
    let live=t.appendingPathComponent("live.mobileprovision"),emptyFile=t.appendingPathComponent("local.p12")
    try PublicSigningInputs.validateImport(live,key:emptyFile,password:"")
    try PublicSigningInputs.validateImport(normal,key:pair,password:expected)
    for (p,k,v,expectedError) in [
        (live,emptyFile,"a deliberately wrong nonempty fixture credential",SigningIdentityProblem.passwordOrIntegrity),
        (normal,t.appendingPathComponent("leaf-only.p12"),expected,.incompleteIdentity),
        (t.appendingPathComponent("absent-profile"),pair,expected,.profileUnreadable)
    ] {
        do { try PublicSigningInputs.validateImport(p,key:k,password:v); preconditionFailure("unusable offline identity was admitted by the import validator") }
        catch let err as SigningIdentityProblem { precondition(err==expectedError) }
    }
    var unbound=good;unbound.envelopeSHA256=nil
    precondition(unbound.summary().permitsConfirmation && !unbound.preliminary(savedFlag:false,storedExpired:false).permitsConfirmation)
    print("PASS: real import admission and later review agree on the exact user credential; no empty fallback for a nonempty value, no certificate-only identity, no missing profile or unbound signing input.")
    print("PASS: explicit password + chain selects exact leaf; CA alone and malformed list cannot authorize; missing versus explicit empty, known-bad password, cert-only, protected and denied states stay distinct.")
}
