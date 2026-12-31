// Simulator-only executable. No production app hook, signing invocation, device, server or broad Keychain query.
#if targetEnvironment(simulator)
import UIKit
import Security
import Foundation

private struct Failed: Error { let stage:String; init(_ s:String){stage=s} }
private struct ObservedStatus: Error { let stage:String, code:OSStatus }
private func demand(_ ok:Bool,_ stage:String)throws { if !ok {throw Failed(stage)} }
private struct SecretIDs:Codable { let empty:String, full:String, originalPID:Int32, ref:Data, material:[String:String] }
private let namespacePrefix="com.raysec.tests.keychain-"
private func service()throws->String {
    guard let id=Bundle.main.bundleIdentifier, id.hasPrefix(namespacePrefix),
        UUID(uuidString:String(id.dropFirst(namespacePrefix.count))) != nil else {throw Failed("namespace")}
    return id + ".private-pkcs12.v1"
}
// A reference is minted from a query with the complete isolated identity, never from a search over the keychain.
private func persistentRef(_ account:String)throws->Data {
    let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:account,
        kSecAttrService as String:try service(), kSecAttrSynchronizable as String:false,
        kSecReturnPersistentRef as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
    var value:CFTypeRef?
    let code=SecItemCopyMatching(q as CFDictionary,&value)
    guard code==errSecSuccess else {throw ObservedStatus(stage:"exact-ref",code:code)}
    guard let ref=value as? Data,!ref.isEmpty else {throw Failed("empty-ref")}
    return ref
}
private func readByMintedRef(_ ref:Data)->(OSStatus,Data?) {
    let q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecValuePersistentRef as String:ref,
        kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
    var v:CFTypeRef?; let code=SecItemCopyMatching(q as CFDictionary,&v);return (code,v as? Data)
}
private func password(_ id:String)throws->String {
    try SecretMigration.resolve(legacy:nil,read:{ try CertificateSecret.read(id) },
                                insert:{_ in throw Failed("unexpected-insert")},retire:{ throw Failed("unexpected-retire") })
}
private func document(_ name:String)->URL {
    FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent(name)
}
private func fixtures()->URL { document("private-synthetic-input") }
private func writeReport(_ r:[String:Any],_ phase:String)throws {
    let bytes=try JSONSerialization.data(withJSONObject:r,options:[.sortedKeys])
    try bytes.write(to:document(phase+".json"),options:.atomic)
}
@MainActor private func probe(_ phase:String)throws->[String:Any] {
    _=try service()
    let fm=FileManager.default, state=document("private-state.json"), input=fixtures()
    let secret=try String(contentsOf:input.appendingPathComponent("password"),encoding:.utf8)
    try demand(secret.utf8.count==32,"synthetic-input")
    if phase=="first" {
        try demand(!fm.fileExists(atPath:state.path),"new-container-required")
        let empty=UUID().uuidString, full=UUID().uuidString
        try demand(try CertificateSecret.read(empty)==nil && CertificateSecret.read(full)==nil,"reserved-accounts-must-be-absent")
        // Do not use a missing legacy item as an empty password.
        do {_ = try password(empty);throw Failed("missing-must-not-be-an-empty-password")}
        catch CredentialError.missing {}
        try demand(try CertificateSecret.isAbsent(empty) && CertificateSecret.isAbsent(full),"initial-presence")
        try CertificateSecret.insertOnlyIfAbsent(Data(),for:empty)
        try demand(try CertificateSecret.read(empty)==Data() && password(empty)=="" && !CertificateSecret.isAbsent(empty),"explicit-empty")
        let profile=input.appendingPathComponent("member.cms"),key=input.appendingPathComponent("selected.p12")
        let proof=try CredentialRecovery.prepare(profile:profile,key:key,password:secret)
        // This isolated probe owns the UUID; production Core Data row checks belong
        // to the separate store tests. Real file generation, leaf and SecItemAdd are used.
        try proof.commit(profile:profile,key:key,requireLiveMissing:{
            try demand(try CertificateSecret.isAbsent(full),"credential-no-longer-missing")
        },addIfAbsent:{bytes in try CertificateSecret.insertOnlyIfAbsent(bytes,for:full)})
        for duplicate in [Data(secret.utf8),Data()] {
            do {try CertificateSecret.insertOnlyIfAbsent(duplicate,for:full);throw Failed("add-only-duplicate-accepted")}
            catch CredentialError.alreadyExists {}
        }
        try demand(try password(full)==secret && !CertificateSecret.isAbsent(full),"explicit-value")
        let ref=try persistentRef(full), observed=readByMintedRef(ref)
        try demand(observed.0==errSecSuccess && observed.1==Data(secret.utf8),"ref-reads-same-value")
        // A racing duplicate must never change another stored passphrase.
        do {try CertificateSecret.insert(Data(),for:full);throw Failed("conflicting-insert-accepted")}
        catch CredentialError.conflict {}
        try demand(try password(full)==secret,"duplicate-did-not-overwrite")
        let material=try P9FixtureReview.stage(input:input,password:try password(full))
        let ids=SecretIDs(empty:empty,full:full,originalPID:getpid(),ref:ref,material:material)
        try JSONEncoder().encode(ids).write(to:state,options:.atomic)
        return ["result":"passed","stage":"first","pid":getpid(),"missingDistinctFromEmpty":true,
                "storedModernAndBERWithExactSources":true,"explicitEmptyRead":true,"nonEmptyRead":true,"conflictingInsertPreserved":true,"verifiedRecoveryAddOnly":true,
                "equalAndUnequalExistingBothRefused":true,"mintedReference":true]
    }
    let ids=try JSONDecoder().decode(SecretIDs.self,from:Data(contentsOf:state))
    try demand(UUID(uuidString:ids.empty) != nil && UUID(uuidString:ids.full) != nil && ids.empty != ids.full && getpid() != ids.originalPID,"different-process-required")
    try demand(try password(ids.empty)=="" && password(ids.full)==secret,"real-keychain-after-relaunch")
    let p9facts=try P9FixtureReview.reopen(input:input,ids:ids.material,password:try password(ids.full))
    let facts=try reviewFixture(input,full:try password(ids.full),empty:try password(ids.empty))
    // Negative choices, separate credential resolution and offline trust are not authorization.
    try CertificateSecret.remove(ids.full)
    try demand(try CertificateSecret.read(ids.full)==nil,"remove")
    let stale=readByMintedRef(ids.ref)
    try demand(stale.0==errSecItemNotFound && stale.1==nil,"removed-persistent-reference")
    try demand(try password(ids.empty)=="","neighbour-preserved")
    try CertificateSecret.remove(ids.empty)
    try demand(try CertificateSecret.read(ids.empty)==nil,"no-leftover")
    try fm.removeItem(at:state)
    var receipt:[String:Any]=facts
    for (key,value) in p9facts {receipt[key]=value}
    receipt["result"]="passed";receipt["stage"]="second";receipt["pid"]=getpid()
    receipt["productionKeychainAcrossRelaunch"]=true;receipt["deletedPersistentRefIsNotFound"]=true
    receipt["exactAccountRemovalPreservedNeighbour"]=true;receipt["exactCleanup"]=true
    return receipt
}
@main
@MainActor final class ProbeApp:UIResponder,UIApplicationDelegate {
    var window:UIWindow?
    private var ran=false
    func application(_ app:UIApplication,didFinishLaunchingWithOptions:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool {
        let w=UIWindow(frame:UIScreen.main.bounds);w.rootViewController=UIViewController();w.makeKeyAndVisible();window=w
        return true
    }
    func applicationDidBecomeActive(_ app:UIApplication) {
        guard !ran else {return}; ran=true
        let phase=ProcessInfo.processInfo.arguments.contains("--second") ? "second":"first"
        Task { @MainActor in
            var result:[String:Any]
            do {result=try probe(phase)}
            catch let e as ObservedStatus { result=Self.observed(e.code,stage:e.stage) }
            catch CredentialError.keychain(let code) { result=Self.observed(code,stage:"production-keychain") }
            catch let e as P9ProbeIssue {result=["result":"failed","stage":"p9-identity-"+e.rawValue]}
            catch let e as IdentityProbeReviewError { result=["result":"failed","stage":"production-identity-"+String(describing:e).lowercased()] }
            catch let e as Failed {result=["result":"failed","stage":e.stage]}
            catch {result=["result":"failed","stage":"unexpected-error"]}
            result["simulatorProtectedDataAvailable"]=UIApplication.shared.isProtectedDataAvailable
            try? writeReport(result,phase) // The host fails on a missing or malformed report.
        }
    }
    static func observed(_ code:OSStatus,stage:String)->[String:Any] {
        let unavailable=[errSecMissingEntitlement,errSecInteractionNotAllowed,errSecNotAvailable,errSecAuthFailed].contains(code)
        return ["result":unavailable ? "system-unavailable":"failed","stage":stage,"osStatus":Int(code)]
    }
}
#endif
