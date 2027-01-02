// Native disk fixtures only. Never touch Documents, a real OS session, a credential or a real library.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

func note(_ stage:String) {
    FileHandle.standardError.write(Data(("[inbox/native] "+stage+"\n").utf8))
}
func stop(_ code:Int32,_ stage:String,error:Error?=nil)->Never {
    var detail=""
    if let error {
        let n=error as NSError
        let group=[NSURLErrorDomain,NSCocoaErrorDomain,NSPOSIXErrorDomain].contains(n.domain) ? n.domain : "other"
        detail=" domain=\(group) code=\(n.code)" // Never log userInfo, paths or URLs.
        if let known=error as? InboxError {detail += " inbox=\(known)"}
    }
    note("FAIL \(stage)\(detail) exit=\(code)");exit(code)
}
func runWorker(_ child:Process,name:String,expected:Int32) {
    note("phase=spawning-\(name)")
    do {try child.run()} catch {stop(67,"worker launch: "+name,error:error)}
    child.waitUntilExit() // The supervisor enforces an outer process-group deadline.
    let rc=child.terminationStatus
    guard child.terminationReason == .exit, rc==expected else {
        let reason=child.terminationReason == .exit ? "exit":"signal"
        stop(68,"unexpected worker result: "+name+" "+reason+"=\(rc) expected=\(expected)")
    }
    note("worker=\(name) expected-exit=\(expected)")
}
let fm=FileManager.default
func expect(_ condition:@autoclosure () throws ->Bool,_ failure:String) throws {
    if try !condition() {stop(73,"assertion: "+failure)}
}
func rejects(_ work:()throws->Void) ->Bool { do { try work(); return false } catch { return true } }
let signature=Data([0x50,0x4b,0x03,0x04]) + Data(repeating:0x77,count:82)
let bytes=Int64(signature.count),row=String(repeating:"a",count:64)
func identity(_ id:UUID)->InboxIdentity {
    InboxIdentity(jobID:id,rowKey:row,manual:true,source:InboxSource(repositoryKey:String(repeating:"d",count:64),bundleID:"test.synthetic",version:"1.0"))
}
func fixture(_ dir:URL,_ content:Data=signature)throws->URL {
    let u=dir.appendingPathComponent(UUID().uuidString)
    try content.write(to:u); return u
}
let ok=TransferResponse(status:200,expected:bytes,range:nil,encoding:nil)
func inbox(_ dir:URL)->DownloadInbox { DownloadInbox(root:dir.appendingPathComponent("inbox")) }
func journal(_ dir:URL)->JobJournal { JobJournal(file:dir.appendingPathComponent("journal.json")) }
func crashWorker(_ dir:URL,id:UUID,point:String)throws {
    let store=inbox(dir),key=identity(id),time=Date(),db=journal(dir)
    var jobs=JobLedger()
    _=jobs.start(.download,title:"https://example.invalid/?secret=NOT-STORED",stage:"Downloading",id:id,systemTransfer:true,now:time)
    try db.write(jobs.records)
    let r=try store.receive(systemFile:fixture(dir),identity:key,response:ok,now:time)
    if point=="delivery" {
        // Recreate the exact names/durable contents of the pre-publication boundary.
        let root=dir.appendingPathComponent("inbox")
        try fm.moveItem(at:root.appendingPathComponent(id.uuidString),to:root.appendingPathComponent(".incoming-"+id.uuidString))
        _exit(23)
    }
    try expect(jobs.restoreInbox(id,trigger:.foreground,generation:0),"live handoff")
    _=jobs.acceptTransferHandoff(id); try db.write(jobs.records)
    let claim=try store.claim(r)
    try expect(claim.receipt.publication != nil,"publication marker not written")
    if point=="cancel" {
        // Simulate the harder case: cancelled inbox but STALE independent running journal.
        try store.revoke(id)
        try expect(fm.fileExists(atPath:claim.file.path),"unlinked leased archive")
    }
    // Exit WITHOUT releasing claim/finishing/cleaning. Kernel tears down this process's state.
    _exit(23)
}
do {
// Targeted, independently runnable P12 regression. Exercise the real spool under
// the exact post-receipt / pre-rename crash layout, not a mock of receive().
func runReceiptOnlyCrash() throws {
    let tmp=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:tmp,withIntermediateDirectories:false)
    defer {try? fm.removeItem(at:tmp)}
    let root=tmp.appendingPathComponent("spool")
    let s=DownloadInbox(root:root,limits:.init(maxEntries:1,maxFileBytes:bytes,totalBytes:bytes,ttl:3600))
    let id=UUID(), k=identity(id), osTemp=try fixture(tmp)
    let r=try s.receive(systemFile:osTemp,identity:k,response:ok)
    let slot=root.appendingPathComponent(id.uuidString),stage=root.appendingPathComponent(".incoming-"+id.uuidString)
    try fm.moveItem(at:slot,to:stage)
    try fm.moveItem(at:stage.appendingPathComponent("archive.ipa"),to:osTemp)
    let restarted=DownloadInbox(root:root,limits:.init(maxEntries:1,maxFileBytes:bytes,totalBytes:bytes,ttl:3600))
    let scan=try restarted.scan()
    try expect(scan.expired.isEmpty && scan.ready.isEmpty,"unaccepted bytes must not authorize completion or expiration")
    try expect(!fm.fileExists(atPath:stage.path),"pre-rename receipt-only crash blocked redelivery")
    let published=try restarted.receive(systemFile:osTemp,identity:k,response:ok)
    try expect(published.identity==r.identity && published.bytes==bytes,"wrong redelivery")
    let claim=try restarted.claim(published)
    try expect(try Data(contentsOf:claim.file)==signature,"wrong bytes after recovery")
    try restarted.release(claim,retain:false)
    // Unknown contents, a future receipt format, a protected/unreadable payload
    // or an already published final slot must stay out of this cleanup route.
    try fm.createDirectory(at:stage,withIntermediateDirectories:false)
    let rf=stage.appendingPathComponent("receipt.json")
    let rec=try JSONEncoder().encode(r);try rec.write(to:rf)
    let extra=stage.appendingPathComponent("future.sidecar");try Data([42]).write(to:extra)
    _=try restarted.scan()
    try expect(fm.fileExists(atPath:rf.path) && (try Data(contentsOf:extra))==Data([42]),"deleted unknown sidecar")
    try fm.removeItem(at:extra)
    try Data("future format".utf8).write(to:rf);_=try restarted.scan()
    try expect(fm.fileExists(atPath:rf.path),"deleted unknown receipt")
    try rec.write(to:rf);try fm.moveItem(at:stage,to:slot);_=try restarted.scan()
    try expect(fm.fileExists(atPath:slot.appendingPathComponent("receipt.json").path),"deleted final slot")
    print("PASS: exact pre-rename crash, immediate same-generation redelivery with quota=1, real bytes claimed, non-owned contents preserved")
}
if CommandLine.arguments.count==2 && CommandLine.arguments[1]=="receipt-only-crash" {try runReceiptOnlyCrash();exit(0)}
if CommandLine.arguments.count==5 && CommandLine.arguments[1]=="worker" {
    guard let id=UUID(uuidString:CommandLine.arguments[3]),["delivery","in-flight","cancel"].contains(CommandLine.arguments[4]) else{stop(64,"invalid crash-worker arguments")}
    try crashWorker(URL(fileURLWithPath:CommandLine.arguments[2]),id:id,point:CommandLine.arguments[4])
    stop(73,"crash worker did not terminate at the boundary")
}
// Process 1: receive an actual HTTP 503 Retry-After, reserve a generation in the production
// journal, then terminate before acknowledgement. No URL or opaque resume data is saved here.
if CommandLine.arguments.count==5 && CommandLine.arguments[1]=="retry-worker" {
    guard let id=UUID(uuidString:CommandLine.arguments[3]),let port=UInt16(CommandLine.arguments[4]),port>0 else {stop(64,"invalid retry-worker arguments")}
    let root=URL(fileURLWithPath:CommandLine.arguments[2])
    let url=URL(string:"http://127.0.0.1:\(port)/retry")!, store=journal(root)
    var b=JobLedger();_=b.start(.download,title:"sensitive source must not be persisted",stage:"Downloading",id:id,systemTransfer:true)
    try store.write(b.records)
    let started=b
    URLSession.shared.dataTask(with:url) { _,response,error in
        var b=started
        guard let r=response as? HTTPURLResponse,error==nil else{stop(69,"missing retry-worker HTTP response",error:error)}
        note("phase=retry-worker-received status=\(r.statusCode)")
        let now=Date()
        let p=DownloadRetry.plan(previous:0,deadline:nil,transient:DownloadRetry.transient(status:r.statusCode,error:error as NSError?),
                                 retryAfter:r.value(forHTTPHeaderField:"Retry-After"),now:now,jitter:0)
        guard case .scheduled(let due,let deadline)=p,due.timeIntervalSince(now)>=11,
              b.reserveDownloadRetry(id,previous:0,at:due,deadline:deadline,now:now) else{stop(70,"server backoff ignored")}
        do {try store.writeDurably(b.records)} catch {stop(71,"durable retry journal",error:error)}
        _exit(34)
    }.resume()
    dispatchMain()
}
guard CommandLine.arguments.count==2 else{stop(64,"missing supervised native fixture")}
note("phase=begin-swift-fixtures")
let dir=fm.temporaryDirectory.appendingPathComponent("download-inbox-test-"+UUID().uuidString,isDirectory:true)
try fm.createDirectory(at:dir,withIntermediateDirectories:true)
defer { try? fm.removeItem(at:dir) }
func subdir()throws->URL {
    let u=dir.appendingPathComponent(UUID().uuidString,isDirectory:true); try fm.createDirectory(at:u,withIntermediateDirectories:false); return u
}
// Simulate a crash between durable library publication and inbox acknowledgement.
// Files are owned fixtures; executable/certificate/root user material is not accessed.
do {
    func check(_ ok: Bool, _ label: String) { precondition(ok,label) }
    let work=try subdir(), store=inbox(work), key=identity(UUID())
    let r=try store.receive(systemFile:fixture(work),identity:key,response:ok)
    let c=try store.claim(r);try store.release(c,retain:true)
    let received=try Data(contentsOf:c.file)
    let root=work.appendingPathComponent("publication"), app=root.appendingPathComponent("Our.app")
    let plist=Data("sealed original info".utf8), file=app.appendingPathComponent("Info.plist")
    check(rejects{ try InboxProjectionWitness.matches(root,sealedInfo:plist) },"missing projection appeared complete")
    try fm.createDirectory(at:app,withIntermediateDirectories:true)
    try Data("wrong original info!".utf8).write(to:file)
    check(rejects{ try InboxProjectionWitness.matches(root,sealedInfo:plist) },"wrong projected bytes accepted")
    try fm.removeItem(at:file)
    let dangling=work.appendingPathComponent("unavailable")
    try fm.createSymbolicLink(at:file,withDestinationURL:dangling)
    check(rejects{ try InboxProjectionWitness.matches(root,sealedInfo:plist) },"inaccessible or linked projection accepted")
    try fm.removeItem(at:file)
    // Same committed receipt, same bytes; failures never discard the archive or mint a publication.
    let after=try store.scan().ready
    check(after==[c.receipt],"receipt changed after failed reconciliation")
    let intact=try Data(contentsOf:c.file);check(intact==received,"last archive changed")
    try plist.write(to:file);try InboxProjectionWitness.matches(root,sealedInfo:plist)
    var stale=c.receipt;stale.publication=UUID()
    check(rejects{try store.acknowledge(stale)},"stale publication was allowed to delete a receipt")
    let prior=try Data(contentsOf:c.file);check(prior==received,"stale acknowledgement changed input")
    try store.acknowledge(c.receipt);try store.acknowledge(c.receipt)
    let empty=try store.scan().ready;check(empty.isEmpty,"exact successful acknowledgement not idempotent")
}
// The same synchronous receive API is called before URLSession releases its own temporary URL.
// An ephemeral OS session drives the portable test; true background launch is a separate iOS check.
final class LocalDelegate:NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let store:DownloadInbox,key:InboxIdentity,generation:Int,done=DispatchSemaphore(value:0)
    init(_ store:DownloadInbox,_ key:InboxIdentity,generation:Int=0) { self.store=store; self.key=key;self.generation=generation }
    func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        guard let response=downloadTask.response as? HTTPURLResponse else{stop(69,"missing download response")}
        note("phase=receive-temp generation=\(generation) status=\(response.statusCode) expected-length=\(response.expectedContentLength)")
        guard response.statusCode==200 && response.expectedContentLength<0 else{stop(69,"unknown-length HTTP 200 assertion")}
        // Shape, not location: if Darwin returns an alias or a short body, the new log can
        // distinguish that from the fixture not starting without weakening the ownership checks.
        var info=stat()
        if lstat(location.path,&info)==0 {
            note("temp-shape regular=\(info.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG)) links=\(info.st_nlink) bytes=\(info.st_size)")
        }
        do { _=try store.receive(systemFile:location,identity:key,response:TransferResponse(http:response),generation:generation) }
        catch {stop(71,"temporary URL handoff generation=\(generation)",error:error)}
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        if let error {stop(69,"URLSession completion generation=\(generation)",error:error)}
        done.signal()
    }
}
if CommandLine.arguments.count==2 {
    let http=URL(fileURLWithPath:CommandLine.arguments[1]),port=try String(contentsOf:http.appendingPathComponent("port"),encoding:.utf8)
    let local=inbox(try subdir()),id=UUID(),delegate=LocalDelegate(local,identity(id))
    let session=URLSession(configuration:.ephemeral,delegate:delegate,delegateQueue:nil)
    note("phase=first-unknown-length-download")
    session.downloadTask(with:URL(string:"http://127.0.0.1:\(port)/synthetic")!).resume()
    guard delegate.done.wait(timeout:.now()+60) == .success else{stop(72,"first transfer timed out")}
    session.finishTasksAndInvalidate()
    guard let received = try local.scan().ready.first(where:{ $0.identity.jobID == id }) else { stop(73,"missing delivered receipt") }
    let c=try local.claim(received)
    try expect(try Data(contentsOf:c.file)==Data(contentsOf:http.appendingPathComponent("expected.zip")),"delegate temp did not survive callback")
    try local.release(c,retain:false)
    // A separately reconnected daemon task is represented by a new real URLSession transfer here.
    // Linux cannot model iOS daemon launch/earliestBeginDate; the exact durable due time is asserted.
    let work=try subdir(),retryID=UUID(),child=Process()
    child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);child.arguments=["retry-worker",work.path,retryID.uuidString,port]
    runWorker(child,name:"503-reservation",expected:34)
    var ledger=JobLedger();ledger.recover(try journal(work).read(),message:"relaunch")
    try expect(ledger.records[0].downloadRetryCount==1 && ledger.records[0].downloadRetryAt != nil,"lost retry budget/deadline")
    try expect(ledger.restoreTransfer(retryID),"known transfer reattachment")
    let retryStore=inbox(work),adapter=LocalDelegate(retryStore,identity(retryID),generation:1)
    let second=URLSession(configuration:.ephemeral,delegate:adapter,delegateQueue:nil)
    note("phase=reattached-download")
    second.downloadTask(with:URL(string:"http://127.0.0.1:\(port)/retry")!).resume()
    guard adapter.done.wait(timeout:.now()+60) == .success else{stop(72,"reattached transfer timed out")};second.finishTasksAndInvalidate()
    let resumed=try retryStore.scan().ready
    try expect(resumed.count==1 && resumed[0].generation==1 && resumed[0].identity.jobID==retryID,"new retry made another import identity")
    try expect(ledger.restoreInbox(retryID,trigger:.foreground,generation:1) && ledger.acceptTransferHandoff(retryID),"recovered delivery not redeemable")
    _=ledger.end(retryID,status:.succeeded,detail:nil)
    try expect(!ledger.reserveDownloadRetry(retryID,previous:1,at:Date(),deadline:Date().addingTimeInterval(10)),"success retried")
    print("PASS: real 503 Retry-After -> flushed retry journal -> process exit -> 200 ZIP, one receipt and original job")
    print("PASS: real loopback HTTP unknown-length ZIP -> URLSessionDownloadDelegate -> production durable inbox")
}
for point in ["delivery","in-flight","cancel"] {
    let d=try subdir(),p=Process(),id=UUID()
    p.executableURL=URL(fileURLWithPath:CommandLine.arguments[0])
    p.arguments=["worker",d.path,id.uuidString,point];runWorker(p,name:point,expected:23)
    let store=inbox(d),scan=try store.scan()
    var jobs=JobLedger(); jobs.recover(try journal(d).read(),message:"relaunch")
    try expect(jobs.records.first?.status == .interrupted,"cold run cannot auto-continue")
    if point=="cancel" { try expect(scan.ready.isEmpty,"revoked archive resurrected"); continue }
    try expect(scan.ready.count==1,"failed to salvage previously delivered bytes")
    let r=scan.ready[0]
    try expect(r.identity==identity(id) && r.bytes==bytes,"recovered wrong transfer")
    try expect(!jobs.restoreInbox(id,trigger:.scheduled,generation:0),"interrupted CPU or cold transfer started in background")
    if point == "in-flight" {
        try expect(!jobs.restoreInbox(id,trigger:.foreground,generation:0),"automatic foreground resurrected interrupted CPU")
    }
    try expect(jobs.restoreInbox(id,trigger: point == "in-flight" ? .userResume : .foreground,generation:0),"authorized import could not resume")
    try expect(jobs.acceptTransferHandoff(id),"missing separate CPU handoff")
    let c=try store.claim(r)
    try expect(r.publication != c.receipt.publication && (r.publication != nil)==(point=="in-flight"),"crash-time publication attempt not distinguished")
    try expect(try Data(contentsOf:c.file)==signature,"reopened archive damaged")
    let receiptBytes=try Data(contentsOf:c.file.deletingLastPathComponent().appendingPathComponent("receipt.json"))
    guard let dict=try JSONSerialization.jsonObject(with:receiptBytes) as? [String:Any],
          let key=dict["identity"] as? [String:Any],let source=key["source"] as? [String:Any]
    else {stop(73,"receipt JSON schema assertion")}
    try expect(Set(key.keys)==["jobID","rowKey","manual","source"] && Set(source.keys)==["repositoryKey","bundleID","version"],"unapproved identity fields")
    let durable=String(decoding:try Data(contentsOf:journal(d).file)+receiptBytes,as:UTF8.self)
    try expect(!durable.contains("://") && !durable.contains("NOT-STORED"),"sensitive URL leaked to disk")
    var gate=DownloadEventGate(),acks=0
    gate.accept { acks+=1 }; gate.event(); gate.drained(); gate.drained()
    try expect(acks==1 && fm.fileExists(atPath:c.file.path),"completion waited for the CPU reader")
    gate.event(); gate.drained(); gate.accept { acks+=1 }
    try expect(acks==2,"reversed system callbacks not acknowledged exactly once")
    try store.release(c,retain:false)
    try expect(try store.scan().ready.isEmpty,"original retained after import")
}
// Same production reducer/receipt/journal as the delegate and scheduler. This tests custody,
// not iOS scheduler timing. A download, a worker grant, and consent to restart are distinct.
do {
    let dir=try subdir(), store=inbox(dir), db=journal(dir), job=UUID()
    var live=JobLedger()
    _=live.start(.download,title:"",stage:"Downloading",id:job,systemTransfer:true)
    let r=try store.receive(systemFile:fixture(dir),identity:identity(job),response:ok)
    try expect(!live.restoreInbox(job,trigger:.scheduled,generation:0),"network delivery is not a processing grant")
    try expect(!live.parkInbox(job,generation:1) && live.parkInbox(job,generation:0),"wrong generation parked")
    try expect(live.records[0].fraction == nil && live.records[0].isParkedImport,"waiting import claimed a percentage")
    try db.writeDurably(live.records)
    var next=JobLedger();next.recover(try db.read(),message:"stopped")
    try expect(next.records[0].isParkedImport && !next.restoreTransfer(job),"staged package became a daemon transfer")
    try expect(!next.restoreInbox(job,trigger:.scheduled,generation:1),"stale grant admitted")
    try expect(next.restoreInbox(job,trigger:.scheduled,generation:0) && next.acceptTransferHandoff(job),"deferred handoff refused")
    try db.writeDurably(next.records)
    var stale = r; stale.generation = 2
    try expect(rejects { _=try store.claim(stale) }, "stale receipt claimed a different generation")
    let c=try store.claim(r)
    _=next.end(job,status:.interrupted,detail:nil,reason:.backgroundTimeExpired)
    try expect(!next.end(job,status:.cancelled,detail:nil),"late cancellation revoked interrupted input")
    try store.release(c,retain:true)
    try expect(try store.scan().ready.count == 1,"expiry lost private file")
    for t in [InboxTrigger.foreground,.scheduled] {
        try expect(!next.restoreInbox(job,trigger:t,generation:0),"Stop or expiry silently restarted")
    }
    var afterForceQuit=JobLedger();afterForceQuit.recover(try db.read(),message:"stopped")
    try expect(afterForceQuit.records[0].requiresInboxConsent && !afterForceQuit.restoreInbox(job,trigger:.foreground,generation:0),"force-quit resurrected work")
    try expect(next.restoreInbox(job,trigger:.userResume,generation:0),"explicit local resume failed")
    _=next.end(job,status:.cancelled,detail:nil)
    for t in [InboxTrigger.scheduled,.foreground,.userResume] {
        try expect(!next.restoreInbox(job,trigger:t,generation:0),"cancellation ignored")
    }
    for kind in [JobKind.install,.sign,.export,.importApp] {
        var bad=JobLedger();_=bad.start(kind,title:"",stage:TaskPhase.waitingImport.rawValue,id:job,systemTransfer:true)
        try expect(!bad.parkInbox(job,generation:0) && !bad.restoreInbox(job,trigger:.scheduled,generation:0),"deferred non-download side effect")
    }
    print("PASS: deferred import custody, exact generation, expiration/Stop/force-quit and no blind install replay")
}
note("phase=http-envelope-ownership-and-negative-cases")
let d=try subdir(),store=inbox(d),id=UUID(),key=identity(id)
let partial=TransferResponse(status:206,expected:bytes-12,range:"bytes 12-\(bytes-1)/\(bytes)",encoding:"identity")
try partial.validate(fileSize:bytes)
try TransferResponse(status:200,expected:nil,range:nil,encoding:nil).validate(fileSize:bytes)
for r in [TransferResponse(status:404,expected:bytes,range:nil,encoding:nil),
          TransferResponse(status:206,expected:bytes,range:"bytes 4-50/543",encoding:nil),
          TransferResponse(status:200,expected:bytes+1,range:nil,encoding:nil)] {
    let src=try fixture(d)
    try expect(rejects { _=try store.receive(systemFile:src,identity:key,response:r) },"bad HTTP output accepted")
    try expect(try Data(contentsOf:src)==signature,"error handler removed unowned file")
}
let bad=try fixture(d,Data(repeating:0x20,count:86)),outside=try fixture(d),link=d.appendingPathComponent("link")
try fm.createSymbolicLink(at:link,withDestinationURL:outside)
for u in [bad,link] { try expect(rejects { _=try store.receive(systemFile:u,identity:key,response:ok) },"non-archive accepted") }
try expect(!InboxIdentity(jobID:id,rowKey:"https://example.invalid/sensitive",manual:false,source:nil).valid,"source URL accepted")
try expect(!InboxSource(repositoryKey:row,bundleID:"a?token=b",version:nil).valid,"unsafe hint accepted")
let r=try store.receive(systemFile:fixture(d),identity:key,response:ok)
let dup=try fixture(d)
try expect(try store.receive(systemFile:dup,identity:key,response:ok)==r && fm.fileExists(atPath:dup.path),"duplicate overwrote prior file or took duplicate")
let badDuplicate=try fixture(d,Data("Not found".utf8))
try expect(try store.receive(systemFile:badDuplicate,identity:key,response:.init(status:404,expected:nil,range:nil,encoding:nil))==r,"rejected duplicate invalidated good receipt")
let conflict=InboxIdentity(jobID:id,rowKey:String(repeating:"e",count:64),manual:false,source:nil)
try expect(rejects { _=try store.receive(systemFile:dup,identity:conflict,response:ok) },"same UUID with a different identity accepted")
let c=try store.claim(r)
try expect(rejects { _=try store.claim(r) },"multiple readers leased same archive")
try store.discard(id)
let later=r.received.addingTimeInterval(3*86400)
try expect(try store.scan(now:later).expired.isEmpty && fm.fileExists(atPath:c.file.path),"TTL deleted active reader")
try store.release(c,retain:true)
try expect(try store.scan(now:later).expired==[id],"expired unleased archive retained")
try expect(try Data(contentsOf:outside)==signature,"outside file mutated")
for terminal in [JobStatus.failed,.cancelled,.succeeded,.handedOff] {
    var j=JobLedger(); _=j.start(.download,title:"",stage:"",id:id,systemTransfer:true); _=j.end(id,status:terminal,detail:nil)
    try expect(!j.restoreInbox(id,trigger:.userResume,generation:0),"revived terminal job")
}
for kind in [JobKind.download,.importApp,.install,.sign,.export] {
    var j=JobLedger(); _=j.start(kind,title:"",stage:"",id:id)
    try expect(!j.restoreInbox(id,trigger:.userResume,generation:0),"receipt created authorization")
}
let cap=DownloadInbox(root:try subdir().appendingPathComponent("inbox"),limits:.init(maxEntries:1,maxFileBytes:bytes,totalBytes:bytes,ttl:24))
let candidates=try (0..<4).map { _ in (try fixture(d),identity(UUID())) }
DispatchQueue.concurrentPerform(iterations:candidates.count) { i in
    let (src,k)=candidates[i]; _=try? cap.receive(systemFile:src,identity:k,response:ok)
}
let winners=try cap.scan().ready
try expect(winners.count==1 && candidates.filter({fm.fileExists(atPath:$0.0.path)}).count==3,"capacity/admission lost or overcommitted a file")
let damagedDir=try subdir(), damaged=inbox(damagedDir), damageID=UUID()
_=try damaged.receive(systemFile:fixture(damagedDir),identity:identity(damageID),response:ok)
let slot=damagedDir.appendingPathComponent("inbox").appendingPathComponent(damageID.uuidString)
try Data("future format".utf8).write(to:slot.appendingPathComponent("receipt.json"))
let emptyID=UUID(),emptyDraft=slot.deletingLastPathComponent().appendingPathComponent(".incoming-"+emptyID.uuidString)
try fm.createDirectory(at:emptyDraft,withIntermediateDirectories:false)
let report=try damaged.scan(now:Date().addingTimeInterval(3*86400))
try expect(report.expired==[emptyID] && fm.fileExists(atPath:slot.appendingPathComponent("archive.ipa").path),"TTL deleted inaccessible/newer committed record or leaked an empty draft")
print("PASS: durable download receipt and job journal across 3 actual process exits; protected ownership, HTTP/range/size gates, foreground authorization, leases/TTL/capacity, cancellation and independent system completion")

note("phase=retry-policy-and-generation-fences")
let now=Date(timeIntervalSince1970:1735689600)
for status in [404,401,403,412,400] {try expect(!DownloadRetry.transient(status:status,error:nil),"permanent status retried")}
for code in [NSURLErrorCancelled,NSURLErrorServerCertificateUntrusted] {try expect(!DownloadRetry.transient(status:nil,error:NSError(domain:NSURLErrorDomain,code:code)),"unsafe retry")}
for code in [NSURLErrorNotConnectedToInternet,NSURLErrorNetworkConnectionLost] {try expect(DownloadRetry.transient(status:nil,error:NSError(domain:NSURLErrorDomain,code:code)),"transient not retried")}
try expect(DownloadRetry.after("Wed, 01 Jan 2025 00:00:30 GMT",now:now)==30,"HTTP-date retry-after")
try expect(DownloadRetry.plan(previous:3,deadline:nil,transient:true,retryAfter:nil,now:now,jitter:0) == .exhausted,"retry cap")
try expect(DownloadRetry.plan(previous:0,deadline:nil,transient:true,retryAfter:"3999",now:now,jitter:1) == .exhausted,"server retry window exceeded")
try expect(DownloadRetry.plan(previous:1,deadline:now,transient:true,retryAfter:nil,now:now,jitter:1) == .exhausted,"expired retry window")
let source=URL(string:"https://synthetic.invalid/archive")!,tag="\"v1\""
func probe(_ address:URL,_ status:Int,_ e:String?,_ n:Int)->DownloadRetry.Probe {
    let r=HTTPURLResponse(url:address,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["ETag":e ?? "","Content-Length":String(n)])
    return DownloadRetry.probe(r,url:source,tag:tag,length:80)
}
try expect(probe(source,200,tag,80) == .same && probe(source,200,"\"v2\"",80) == .changed && probe(source,200,tag,76) == .changed,"ETag/length mismatch accepted")
try expect(probe(source,412,tag,80) == .changed && probe(source,200,"W/"+tag,80) == .unknown,"weak/rejected native resume")
try expect(probe(URL(string:"https://other.invalid/archive")!,200,tag,80) == .unknown,"different resource accepted")
var canceled=JobLedger();let canceledID=UUID()
_=canceled.start(.download,title:"",stage:"Downloading",id:canceledID,systemTransfer:true)
let t=now.addingTimeInterval(9),end=now.addingTimeInterval(90)
try expect(canceled.reserveDownloadRetry(canceledID,previous:0,at:t,deadline:end,now:now),"reserve generation")
try expect(!canceled.reserveDownloadRetry(canceledID,previous:0,at:t,deadline:end,now:now),"late callback scheduled duplicate generation")
_=canceled.end(canceledID,status:.cancelled,detail:nil)
try expect(!canceled.reserveDownloadRetry(canceledID,previous:1,at:t,deadline:end,now:now),"cancelled transfer resurrected")
print("PASS: retry classification, generation fences, Retry-After dates, budget expiry and native-resume representation guards")
let generationDir=try subdir(),gInbox=inbox(generationDir),gID=UUID()
_=try gInbox.receive(systemFile:fixture(generationDir),identity:identity(gID),response:ok)
let newest=try gInbox.receive(systemFile:fixture(generationDir),identity:identity(gID),response:ok,generation:1)
try expect(newest.generation==1,"superseded unleased generation blocked complete replacement")
let late=try fixture(generationDir)
try expect(rejects{_=try gInbox.receive(systemFile:late,identity:identity(gID),response:ok)},"late OS delivery replaced newer generation")
try expect(try gInbox.scan(now:Date().addingTimeInterval(3*86400)).expiredGenerations==[gID:1],"TTL not fenced to the correct generation")
var dormant=JobLedger(),freshLedger=JobLedger();let dormantID=UUID()
_=dormant.start(.download,title:"",stage:"Downloading",id:dormantID,systemTransfer:true)
_=dormant.reserveDownloadRetry(dormantID,previous:0,at:t,deadline:end,now:now)
freshLedger.recover(dormant.records,message:"relaunch")
try expect(freshLedger.canRevokeDormant(dormantID) && freshLedger.revokeDormant(dormantID),"cannot cancel prior to daemon reattachment")
try expect(!freshLedger.restoreTransfer(dormantID) && !freshLedger.restoreInbox(dormantID,trigger:.userResume,generation:0),"late OS transfer revived revoked intent")

} catch {stop(74,"synthetic fixture operation threw",error:error)}
