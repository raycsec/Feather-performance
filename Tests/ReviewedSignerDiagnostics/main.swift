import Foundation

// Only legacy library-hint dependencies; no simulator, account, Keychain or real credential.
enum LibraryPayload { static func publishedSnapshot(_ id:UUID)->Bool { false }; static func projection(_ id:UUID)->URL { URL(fileURLWithPath:"/unavailable") } }
enum LibraryWriteMarker { static func isVersionOne(_ u:URL)->Bool { false } }
let home = URL(fileURLWithPath:CommandLine.arguments[1]); let fm = FileManager.default
let app=home.appendingPathComponent("Fixture.app")
try fm.createDirectory(at:app,withIntermediateDirectories:false)
let info:[String:Any]=["CFBundleIdentifier":"org.example.diagnostic","CFBundleName":"Fixture","CFBundleExecutable":"Fixture","CFBundlePackageType":"APPL","CFBundleVersion":"1"]
try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:app.appendingPathComponent("Info.plist"))
let trace=ReviewedSignerTrace()
var checkCount=0
func check(_ status:Int32,_ reason:DiagnosticReason,_ expected:String?,_ observer:ReviewedSignerTrace = trace) throws {
    do {
        try observer.check(status:status){checkCount+=1;return ImportInspection.signedOutputIssue(app)}
        preconditionFailure("failed fixture unexpectedly accepted")
    } catch let issue as ReviewedSignerFailure {
        precondition(issue.diagnosticReason==reason && issue.member==expected && issue.errorCode==Int(status))
        let local=DiagnosticLocal(error:issue)
        let decoded=try JSONDecoder().decode(DiagnosticLocal.self,from:JSONEncoder().encode(local))
        precondition(local==decoded && local.relativePath==expected && local.code==Int(status) && local.domain == .reviewedSigner)
    }
}
try check(-1,.signerUnspecified,nil); try check(-2,.signingReviewChanged,nil)
trace.record(3,member:"PlugIns/Widget.appex/_CodeSignature/CodeResources")
trace.record(4,member:"/Users/example/material.p12")
try check(-1,.signerWriteSeal,"PlugIns/Widget.appex/_CodeSignature/CodeResources")
precondition(checkCount==0)
for (code,reason) in [(1,DiagnosticReason.invalidInfo),(2,.signerReadResources),(4,.signerExecutable),(5,.signerTargetClaims),(6,.signerProfileEmbedding)] {
    let o=ReviewedSignerTrace();o.record(Int32(code),member:"Frameworks/Widget.framework/secret.p12");try check(-1,reason,nil,o)
}
let n=ReviewedSignerTrace();n.record(921,member:"/tmp/secret");try check(-78,.signerUnspecified,nil,n)
try check(0,.signerOutputProfile,"embedded.mobileprovision")
try Data("fixture marker, not a provisioning profile".utf8).write(to:app.appendingPathComponent("embedded.mobileprovision"))
try check(0,.signerOutputSeal,"_CodeSignature/CodeResources")
try fm.createDirectory(at:app.appendingPathComponent("_CodeSignature"),withIntermediateDirectories:false)
try Data("test".utf8).write(to:app.appendingPathComponent("_CodeSignature/CodeResources"))
try Data("unsigned fixture".utf8).write(to:app.appendingPathComponent("Fixture"))
try check(0,.signerOutputExecutable,nil)
try trace.check(status:0){nil} // No claim of actual signing/OS acceptance.
precondition(checkCount==3 && !ImportInspection.candidate(app))
for p in ["/Users/test/_CodeSignature/CodeResources","../Info.plist","plug-ins/http:","PlugIns/Password.appex/Info.plist","token","/","Foo/F.json","abc\n.x"] {
    precondition(ReviewedSignerFailure.safeMember(p)==nil)
}
print("PASS: unchanged eligibility and checked return/cause/output/member through Swift diagnostics; no real signing identity or installer.")
