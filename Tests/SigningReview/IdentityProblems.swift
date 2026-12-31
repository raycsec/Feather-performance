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

/// Prepared from real fixture P12 and full CMS; no real Keychain access here.
/// The product binding supplies the fresh SQLite and Keychain checks. Apple tests
/// separately exercise those actual components on newly created records.
@MainActor func credentialRecoveryFixtures(_ t:URL)throws {
    let key=t.appendingPathComponent("chain.p12"),p=t.appendingPathComponent("chain-match.mobileprovision")
    let pw="fixture-known-value"
    let missing=PublicSigningInputs.inspect(p,key:key,credential:.unavailable(.secretMissing))
    precondition(missing.summary().canOfferMissingCredentialRecovery && !missing.summary().permitsConfirmation)
    precondition(!missing.preliminary(savedFlag:true,storedExpired:false).canOfferMissingCredentialRecovery)
    precondition(!PublicSigningInputs.inspect(p,key:key,credential:.unavailable(.legacyConflict)).summary().canOfferMissingCredentialRecovery)
    precondition(!PublicSigningInputs.inspect(p,key:nil,credential:.unavailable(.secretMissing)).summary().canOfferMissingCredentialRecovery)
    let proof=try CredentialRecovery.prepare(profile:p,key:key,password:pw)
    var adds=0,stored:Data?
    func add(_ bytes:Data)throws {
        guard stored==nil else {throw SigningIdentityProblem.alreadyPresent}
        stored=bytes;adds+=1
    }
    func reject(_ action:()throws->Void,as wanted:SigningIdentityProblem)throws {
        do {try action();preconditionFailure("unexpected consent or credential write")}
        catch let e as SigningIdentityProblem {precondition(e==wanted)}
    }
    try reject({_=try CredentialRecovery.prepare(profile:p,key:key,password:"deliberately-not-the-password")},as:.passwordOrIntegrity)
    try reject({_=try CredentialRecovery.prepare(profile:t.appendingPathComponent("chain-ca-only.mobileprovision"),key:key,password:pw)},as:.certificateNotListed)
    try reject({try proof.commit(profile:p,key:key,requireLiveMissing:{ throw SigningIdentityProblem.selectionChanged },addIfAbsent:add)},as:.selectionChanged)
    try reject({try proof.commit(profile:p,key:key,now:.distantFuture,requireLiveMissing:{},addIfAbsent:add)},as:.certificateDate)
    precondition(adds==0 && stored==nil)
    try proof.commit(profile:p,key:key,requireLiveMissing:{},addIfAbsent:add)
    precondition(adds==1 && stored==Data(pw.utf8))
    // Simulate an intervening independent insertion. Even identical content is
    // not authorization to replace the existing item; differing content stays untouched.
    stored=Data("preexisting-different".utf8)
    try reject({try proof.commit(profile:p,key:key,requireLiveMissing:{},addIfAbsent:add)},as:.alreadyPresent)
    precondition(adds==1 && stored==Data("preexisting-different".utf8))
    let duplicate=t.appendingPathComponent("repair-fixture-copy.p12")
    try Data(contentsOf:key).write(to:duplicate,options:.withoutOverwriting)
    let changed=try CredentialRecovery.prepare(profile:p,key:duplicate,password:pw)
    try Data(contentsOf:key).write(to:duplicate,options:.atomic)
    try reject({try changed.commit(profile:p,key:duplicate,requireLiveMissing:{},addIfAbsent:add)},as:.selectionChanged)
    precondition(adds==1)
    let emptyFile=t.appendingPathComponent("local.p12"),live=t.appendingPathComponent("live.mobileprovision")
    do { _=try CredentialRecovery.prepare(profile:live,key:emptyFile,password:"");preconditionFailure("blank field is not an explicit empty credential") }
    catch is CancellationError {}
    do { _=try CredentialRecovery.prepare(profile:p,key:key,password:pw,confirmEmpty:true);preconditionFailure("stale empty checkbox") }
    catch is CancellationError {}
    let empty=try CredentialRecovery.prepare(profile:live,key:emptyFile,password:"",confirmEmpty:true)
    stored=nil
    try empty.commit(profile:live,key:emptyFile,requireLiveMissing:{},addIfAbsent:add)
    precondition(adds==2 && stored==Data())
    print("PASS: explicit missing-item repair admits only the exact proven credential on the same generation; mismatch, expiry, changed source, non-live record and duplicate never overwrite.")
}
