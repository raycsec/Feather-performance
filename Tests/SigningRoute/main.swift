import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

let fm=FileManager.default,helper=CommandLine.arguments[1]
let inputSeal=String(repeating:"a",count:64),outputSeal=String(repeating:"b",count:64)
func expect(_ c:@autoclosure ()throws->Bool,_ why:String) throws {if try !c(){fatalError(why)}}
func rejects(_ block:()throws->Void)->Bool {do {try block();return false} catch {return true}}
struct DB {
    let directory:URL
    @discardableResult func call(_ verb:String,_ kind:String,_ id:UUID)throws->Int {
        let p=Process(),out=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/env")
        p.arguments=["python3","-B",helper,directory.appendingPathComponent("facts.sqlite").path,verb,kind,id.uuidString]
        p.standardOutput=out;try p.run();p.waitUntilExit()
        guard p.terminationStatus==0 else {throw RouteProblem.unexpected}
        return Int(String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)) ?? 0
    }
    func has(_ k:RouteResultKind,_ id:UUID)throws->Bool { try call("has", k == .imported ? "imported" : "signed",id)==1 }
}
func checkDir(_ u:URL)throws {try fm.createDirectory(at:u,withIntermediateDirectories:true)}
func journal(_ u:URL)->RouteJournal {RouteJournal(directory:u.appendingPathComponent("routes"))}
if CommandLine.arguments.count==5 {
    let d=URL(fileURLWithPath:CommandLine.arguments[3]),point=CommandLine.arguments[4]
    let j=journal(d),db=DB(directory:d)
    var b=try j.read()
    let r=try b.beginImport(route:nil),input=r.importAttempt!.publicationID
    try j.write(b)
    if point=="duringImport" {_exit(29)}
    if point=="reusedInput" {
        let existing=UUID()
        try db.call("record","imported",existing)
        try b.checkpointInput(r.id,job:r.importAttempt!.jobID,generation:.init(version:existing,manifest:inputSeal));try j.write(b)
        _exit(29) // Verified cache hit; proposed publicationID does not exist in DB.
    }
    try db.call("record","imported",input)
    if point=="importCommitted" {_exit(29)}
    try b.imported(r.id,job:r.importAttempt!.jobID,result:input);try j.write(b)
    if point=="waitingForIdentity" {_exit(29)}
    let a=try b.confirmSigning(r.id,imported:input)
    try j.write(b) // persisted first. No request, identity, source URL or options can be replayed.
    if point=="beforeSigner" {_exit(29)}
    try db.call("record","explicit-worker",a.jobID) // synthetic count, not an Apple signature
    if point=="duringSigner" {_exit(29)}
    try b.checkpointOutput(r.id,job:a.jobID,generation:.init(version:a.publicationID,manifest:outputSeal));try j.write(b)
    if point=="sealedNotCommitted" {_exit(29)}
    try db.call("record","signed",a.publicationID)
    if point=="signedCommitted" {_exit(29)}
    if point=="lateFailedAfterCommit" {
        try b.signed(r.id,job:a.jobID,result:nil);try j.write(b);_exit(29)
    }
    fatalError("bad point")
}
let temp=fm.temporaryDirectory.appendingPathComponent("feather-route-"+UUID().uuidString)
try checkDir(temp)
defer {try? fm.removeItem(at:temp)}
for point in ["duringImport","importCommitted","reusedInput","waitingForIdentity","beforeSigner","duringSigner","sealedNotCommitted","signedCommitted","lateFailedAfterCommit"] {
    let d=temp.appendingPathComponent(point);try checkDir(d)
    let db=DB(directory:d),j=journal(d),p=Process()
    p.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);p.arguments=[helper,"worker",d.path,point]
    try p.run();p.waitUntilExit();try expect(p.terminationStatus==29,"child did not terminate at boundary")
    var b=try j.read();let old=b.routes[0],id=old.id
    try b.reconcile(live:[id],has:{_,_ in fatalError("live worker should not be reconciled")})
    try expect(b.route(id)==old,"live work retired too early")
    let dispatches=try db.call("count","explicit-worker",id)
    for _ in 0..<3 {try b.reconcile(live:[],has:db.has);try j.write(b);b=try j.read()}
    let r=b.route(id)!
    switch point {
    case "duringImport":
        try expect(r.phase == .needsFile && r.note == .reselectFile,"missing input was silently reopened")
    case "importCommitted","waitingForIdentity":
        try expect(r.phase == .chooseIdentity && r.importedID==old.importAttempt?.publicationID,"exact import not retained")
        let reused=try b.fromLibrary(r.importedID!);try expect(reused.id==r.id,"opening same imported row made a second route")
    case "reusedInput":
        try expect(r.phase == .chooseIdentity && r.importedID == r.storedInput?.version && r.importedID != r.importAttempt?.publicationID,"verified dedup input lost")
        try expect(r.storedInput?.manifest == inputSeal,"stored input seal lost")
        try expect(rejects { _=try b.confirmSigning(r.id,imported:r.importAttempt!.publicationID) },"replaced the actual verified input")
    case "sealedNotCommitted":
        try expect(r.phase == .reviewAndConfirm && r.signedID == nil && r.note == .unconfirmedSnapshot && r.preparedOutput?.manifest == outputSeal,"sealed draft promoted without signed DB row")
        let replacement=try b.confirmSigning(r.id,imported:r.importedID!)
        try expect(replacement != old.signAttempt && b.route(r.id)?.preparedOutput == nil,"new attempt inherited another output")
        try expect(rejects {try b.checkpointOutput(r.id,job:old.signAttempt!.jobID,generation:.init(version:replacement.publicationID,manifest:outputSeal))},"stale worker attached its output to new attempt")
    case "beforeSigner","duringSigner":
        try expect(r.phase == .reviewAndConfirm && r.note == .signingInterrupted,"signing auto-replayed after restart")
        try expect(rejects { _=try b.confirmSigning(id,imported:UUID()) },"different app accepted")
        let a=try b.confirmSigning(id,imported:r.importedID!)
        try expect(a != r.signAttempt && b.route(id)?.priorChildren?.last?.jobID==r.signAttempt?.jobID,"new explicit confirmation reused or lost stale signer identity")
        try j.write(b); b=try j.read()
        try expect(rejects {_=try b.confirmSigning(id,imported:r.importedID!)},"double tap starts second signer")
        try expect(rejects {try b.signed(id,job:r.signAttempt!.jobID,result:nil)},"late callback ended newer attempt")
    default:
        try expect(r.phase == .signed && r.signedID==old.signAttempt?.publicationID,"real committed signed row ignored")
        try expect(rejects { _=try b.confirmSigning(id,imported:r.importedID!) },"successful signing automatically repeated")
        try db.call("remove","signed",r.signedID!);try b.reconcile(live:[],has:db.has)
        try expect(b.route(id)?.note == .signedItemMissing,"deleted output advertised as available")
    }
    try expect(try db.call("count","explicit-worker",id)==dispatches,"recovery dispatched work")
    try expect(try db.call("count","imported",id)==(point=="duringImport" ? 0 : 1),"duplicated import")
    let doc=try JSONSerialization.jsonObject(with:Data(contentsOf:j.directory.appendingPathComponent("routes-v1.json"))) as! [String:Any]
    let row=(doc["routes"] as! [[String:Any]])[0]
    try expect(Set(row.keys).isSubset(of:["id","created","updated","phase","note","importAttempt","signAttempt","importedID","signedID","priorChildren","storedInput","preparedOutput"]),"unexpected persisted fields")
    for key in ["storedInput","preparedOutput"] {
        if let g=row[key] as? [String:Any] {try expect(Set(g.keys)==["version","manifest"],"secret or executable request persisted with checkpoint")}
    }
    for key in ["importAttempt","signAttempt"] {if let a=row[key] as? [String:Any] {try expect(Set(a.keys)==["jobID","publicationID"],"worker params persisted")}}
}
var book=RouteBook()
let prior=UUID(),fromLibrary=try book.fromLibrary(prior)
try expect(fromLibrary.importAttempt==nil,"library input rehashed/imported")
try book.keepExisting(fromLibrary.id,imported:prior)
try expect(book.route(fromLibrary.id)?.phase == .keptExisting && book.route(fromLibrary.id)?.signAttempt==nil,"existing signature forced through signing")
let new=try book.beginImport(route:nil)
let bad=RouteGeneration(version:prior,manifest:"https://example.invalid/secret")
try expect(rejects {try book.checkpointInput(new.id,job:new.importAttempt!.jobID,generation:bad)},"non-seal accepted")
let good=RouteGeneration(version:prior,manifest:inputSeal)
try expect(good.matches(version:prior,manifest:inputSeal) && !good.matches(version:prior,manifest:outputSeal) && !good.matches(version:UUID(),manifest:inputSeal),"generation not bound to exact version+seal")
try book.checkpointInput(new.id,job:new.importAttempt!.jobID,generation:good)
try expect(rejects { try book.imported(new.id,job:new.importAttempt!.jobID,result:UUID()) },"alternate completed input substituted")
try book.imported(new.id,job:new.importAttempt!.jobID,result:prior)
try expect(book.route(new.id)?.importedID==prior,"index hit was replaced by proposed UUID")
let intact=journal(temp.appendingPathComponent("unreadable"));try intact.write(book)
try Data("newer-or-damaged".utf8).write(to:intact.directory.appendingPathComponent("routes-v1.json"))
try expect(rejects {_=try intact.read()},"unreadable history silently became empty")
try expect(try Data(contentsOf:intact.directory.appendingPathComponent("routes-v1.json"))==Data("newer-or-damaged".utf8),"unreadable checkpoint overwritten")
print("PASS: nine actual process exits, exact SQLite commit reconciliation, explicit confirmation required, no duplicate dispatch, skipped pre-signed package and redacted bounded route state")
