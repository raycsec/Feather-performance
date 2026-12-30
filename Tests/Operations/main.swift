import Foundation

// Exercise the actual production journal/reducer/cleaner (not a model of them).
struct TestFailure: Error, CustomStringConvertible { let description: String }
func check(_ value: @autoclosure () throws -> Bool, _ message: String, line: UInt = #line) throws {
	guard try value() else { throw TestFailure(description: "line \(line): \(message)") }
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("FeatherJobTests-\(UUID().uuidString)")
try fm.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? fm.removeItem(at: root) }

let first = UUID(), second = UUID()
var running = JobLedger()
try check(running.start(.download, title: "Package", stage: "Download", id: first), "start first")
try check(!running.start(.sign, title: "duplicate", stage: "", id: first), "deduplicate")
try check(running.progress(first, stage: "Download", current: 25, total: -1, unit: .bytes), "unknown length")
try check(running.records[0].fraction == nil && running.records[0].current == 25, "bytes but no fake fraction")
try check(running.progress(first, stage: "Download", current: 50, total: 100, unit: .bytes), "measured length")
try check(running.records[0].fraction == 0.5, "true fraction")
try check(!running.progress(first, stage: "Download", current: 30, total: 100, unit: .bytes), "stale delegate")
try check(running.progress(first, stage: "Download", current: 105, total: 100, unit: .bytes), "inconsistent length")
try check(running.records[0].fraction == nil, "do not clamp overshoot to 100%")
try check(running.progress(first, stage: "Extracting", current: nil, total: nil, unit: .items), "new stage")
try check(running.records[0].current == nil && running.records[0].total == nil, "stage resets counters")
try check(!running.progress(first, stage: "Download", current: 200, total: 200, unit: .bytes), "reject prior stage")
try check(running.start(.install, title: "Other", stage: "Confirmation", id: second), "parallel attempts")
try check(running.end(second, status: .cancelled, detail: nil), "cancel")
try check(!running.end(second, status: .succeeded, detail: nil), "cannot overturn cancellation")
try check(!running.progress(second, stage: "Install", current: 1, total: 2, unit: .items), "ignore late progress")

let journal = JobJournal(file: root.appendingPathComponent("state/jobs.json"))
try check(try journal.read().isEmpty, "no journal yet")
try journal.write(running.records)
try check(try journal.read() == running.records.map(JobJournal.redacted), "atomic round trip")
var relaunched = JobLedger()
relaunched.recover(try journal.read(), message: "Check the result before retrying.")
try check(relaunched.records.map(\.id) == [second, first], "stable newest-first order")
try check(relaunched.records[0].status == .cancelled, "terminal result preserved")
try check(relaunched.records[1].status == .interrupted && relaunched.records[1].stage == "Extracting", "recover last safe stage")
try check(!relaunched.end(first, status: .succeeded, detail: nil), "no accidental replay")
let retry = UUID()
try check(relaunched.start(.importApp, title: "Package", stage: "Copy", id: retry), "explicit retry, fresh attempt")
for _ in 0..<(JobLedger.historyLimit + 7) {
	let id = UUID()
	relaunched.start(.export, title: "", stage: "Archive", id: id)
	relaunched.end(id, status: .succeeded, detail: nil)
}
try check(relaunched.records.count == JobLedger.historyLimit + 1, "bounded terminal history")
try check(relaunched.records.contains { $0.id == retry && $0.status == .running }, "never evict active requests")
try journal.write(relaunched.records)
try check(try journal.read() == relaunched.records.map(JobJournal.redacted), "replaced journal is readable")
try Data("not json".utf8).write(to: journal.file)
do {
	_ = try journal.read()
	throw TestFailure(description: "corrupt journal must not appear empty")
} catch is DecodingError { }

let temp = root.appendingPathComponent("app-tmp")
let unrelated = root.appendingPathComponent("outside")
try fm.createDirectory(at: temp, withIntermediateDirectories: false)
try fm.createDirectory(at: unrelated, withIntermediateDirectories: false)
let sentinel = unrelated.appendingPathComponent("keep")
try Data("keep".utf8).write(to: sentinel)
let cutoff = Date().addingTimeInterval(60)
func makeDirectory(_ name: String) throws -> URL {
	let url = temp.appendingPathComponent(name)
	try fm.createDirectory(at: url, withIntermediateDirectories: false)
	return url
}
let stale = try makeDirectory("FeatherImport_\(UUID())")
let active = try makeDirectory("FeatherInstall_\(UUID())")
let fresh = try makeDirectory("FeatherSigning_\(UUID())")
try fm.setAttributes([.modificationDate: cutoff.addingTimeInterval(120)], ofItemAtPath: fresh.path)
let unknown = try makeDirectory("provider-owned")
let lookalike = try makeDirectory("FeatherInstall_not-a-uuid")
let shared = try makeDirectory("FeatherDownloads")
let symlink = temp.appendingPathComponent("FeatherTweak_\(UUID())")
try fm.createSymbolicLink(at: symlink, withDestinationURL: unrelated)
try fm.createSymbolicLink(at: stale.appendingPathComponent("outside"), withDestinationURL: unrelated)
let ownedNameButFile = temp.appendingPathComponent("FeatherDownload_\(UUID())")
try Data().write(to: ownedNameButFile)
JobWorkspaceCleaner.sweep(root: temp, before: cutoff, protectedNames: [active.lastPathComponent])
try check(!fm.fileExists(atPath: stale.path), "remove only stale owned directory")
for preserved in [active, fresh, unknown, lookalike, shared, symlink, sentinel, ownedNameButFile] {
	try check(fm.fileExists(atPath: preserved.path), "preserve \(preserved.lastPathComponent)")
}
// The admission reducer is used by the actual async wait queue. Constrained mode does not
// evict in-flight work; signing is process-wide single-flight without head-of-line blocking.
var pool = JobAdmission()
let s1 = UUID(), s2 = UUID(), io1 = UUID(), io2 = UUID()
try check(pool.enqueue(s1, resource: .sign), "enqueue sign")
try check(!pool.enqueue(s1, resource: .io), "prevent double acquisition")
_ = pool.enqueue(s2, resource: .sign)
_ = pool.enqueue(io1, resource: .io)
_ = pool.enqueue(io2, resource: .io)
try check(pool.admit(constrained: false) == [s1, io1], "one sign plus independent IO")
try check(pool.admit(constrained: true).isEmpty && pool.active.count == 2, "no preemption during pressure")
pool.release(s1)
try check(pool.admit(constrained: true).isEmpty, "pressure limit is one")
pool.release(io1)
try check(pool.admit(constrained: true) == [s2], "FIFO sign")
pool.withdraw(io2)
try check(pool.admit(constrained: false).isEmpty && pool.pending.isEmpty, "withdraw queued without running")
let dev1 = UUID(), dev2 = UUID(), moreIO = UUID()
_ = pool.enqueue(dev1, resource: .deviceInstall)
_ = pool.enqueue(dev2, resource: .deviceInstall)
_ = pool.enqueue(moreIO, resource: .io)
try check(pool.admit(constrained: true) == [dev1], "device lane independent from CPU/IO")
try check(pool.admit(constrained: false) == [moreIO], "independent IO can use spare budget")
pool.release(dev1)
try check(pool.admit(constrained: true) == [dev2], "never launch two device installers")
let ota = UUID()
_ = running.start(.install, title: "", stage: "Sending package", id: ota)
try check(running.end(ota, status: .handedOff, detail: "Result unknown"), "record transfer handoff")
try check(!running.end(ota, status: .succeeded, detail: nil), "handoff is not installation success")
try journal.write(running.records)
try check(try journal.read().first(where: { $0.id == ota })?.status == .handedOff, "persist the unverified result")
let q = UUID()
_ = running.start(.export, title: "", stage: "Preparing", id: q)
try check(running.progress(q, stage: JobLedger.waitingStage, current: nil, total: nil, unit: .items), "queued")
try check(running.progress(q, stage: "Preparing", current: nil, total: nil, unit: .items), "resume previous admission stage")

// Only a real, formerly system-owned transfer can be reattached. Never revive a cancelled
// transfer, local signer, or bytes already handed back to the application for unpacking.
let transfer = UUID()
_ = running.start(.download, title: "", stage: "Downloading", id: transfer, systemTransfer: true)
var afterKill = JobLedger()
afterKill.recover(running.records, message: "Interrupted")
try check(afterKill.restoreTransfer(transfer), "reattach actual background transfer")
try check(!afterKill.restoreTransfer(first), "CPU work cannot revive as transfer")
try check(afterKill.acceptTransferHandoff(transfer), "handoff once")
try check(!afterKill.acceptTransferHandoff(transfer), "ignore duplicate handoff")
var afterHandoff = JobLedger()
afterHandoff.recover(afterKill.records, message: "Interrupted")
try check(!afterHandoff.restoreTransfer(transfer), "never replay after CPU processing starts")
let cancelledDownload = UUID()
_ = running.start(.download, title: "", stage: "Downloading", id: cancelledDownload, systemTransfer: true)
_ = running.end(cancelledDownload, status: .cancelled, detail: nil)
try check(!running.restoreTransfer(cancelledDownload), "never reattach cancelled transfers")
print("PASS: admission limits, fair waiting, transfer handoff and relaunch")
print("PASS: job lifecycle, journal recovery, late events, bounded history and safe workspace cleanup")

// Reproducible policy/throughput tests use injected clocks and operating conditions, never host speed.
let healthy=JobEnvironment(foreground:true,cores:6,thermal:false,lowPower:false,memoryWarning:false,availableMemory:2<<30,freeDisk:10<<30)
func adaptiveChecks() throws {
    let big=UUID(),next=UUID(),small=UUID(),net=UUID(),device=UUID()
    var a=JobAdmission()
    _=a.enqueue(big,resource:.io,inputBytes:20<<30,now:0);_=a.enqueue(next,resource:.io,inputBytes:20<<30,now:0)
    try check(a.admit(healthy,now:0).grants==[big],"bounded spare slot held briefly")
    _=a.enqueue(net,resource:.network,now:0.1);_=a.enqueue(device,resource:.deviceInstall,now:0.1)
    try check(a.admit(healthy,now:0.1).grants==[net,device],"reserve must not block independent lanes")
    _=a.enqueue(small,resource:.io,inputBytes:32<<10,now:0.2)
    try check(a.admit(healthy,now:0.2).grants==[small],"late small input starts alongside 20GiB input")
    a.release(small)
    try check(a.admit(healthy,now:2).grants==[next],"bulk borrows unused spare")
    for policy in [JobEnvironment(foreground:false,cores:8,thermal:false,lowPower:false,memoryWarning:false,availableMemory:2<<30,freeDisk:8<<30),
                   .init(foreground:true,cores:8,thermal:true,lowPower:false,memoryWarning:false,availableMemory:2<<30,freeDisk:8<<30),
                   .init(foreground:true,cores:8,thermal:false,lowPower:false,memoryWarning:false,availableMemory:12<<20,freeDisk:8<<30),
                   .init(foreground:true,cores:8,thermal:false,lowPower:false,memoryWarning:false,availableMemory:2<<30,freeDisk:64<<20)] {
        try check(a.admit(policy,now:3).grants.isEmpty && a.active.count==4 && a.summary(policy).ioLimit==1,"pressure must not evict native work")
    }
    var b=JobAdmission()
    let request=UUID()
    _=b.enqueue(request,resource:.io,inputBytes:8<<30,minimumScratchBytes:11<<30,now:0)
    try check(b.admit(healthy,now:0).rejectSpace==[request],"proven minimum cannot fit")
    let one=UUID(),two=UUID();_=b.enqueue(one,resource:.io,minimumScratchBytes:6<<30,now:0);_=b.enqueue(two,resource:.io,minimumScratchBytes:6<<30,now:0)
    try check(b.admit(healthy,now:0).grants==[one],"combined minimum cannot overcommit")
    b.release(one);try check(b.admit(healthy,now:1).grants==[two],"released reservation")
    var storm=JobAdmission();let ids=(0..<1000).map{_ in UUID()}
    var offered=Set<UUID>()
    for (i,id) in ids.enumerated() {
        let ok=storm.enqueue(id,resource:[JobResource.io,.network,.sign,.deviceInstall][i%4],inputBytes:i%3==0 ? 1<<30:64<<10,now:0)
        if ok {offered.insert(id)}
        try check(storm.pending.count<=JobAdmission.maxPending,"bounded pressure")
    }
    try check(offered.count==JobAdmission.maxPending,"bounded waiting slots should be utilized")
    let withdrawn=Set(ids.enumerated().compactMap{$0.offset%7==0 && offered.contains($0.element) ? $0.element:nil})
    withdrawn.forEach{storm.withdraw($0)}
    var seen=Set<UUID>()
    for tick in 0..<80 {
        let grants=storm.admit(healthy,now:Double(tick)).grants,s=storm.summary(healthy)
        try check(s.activeSign<=1 && s.activeDevice<=1 && s.activeIO<=2 && s.activeNetwork<=2,"overcommitted resource")
        for id in grants {try check(!withdrawn.contains(id) && seen.insert(id).inserted,"cancelled/duplicate grant")}
        for id in Array(storm.active.keys){storm.release(id)}
    }
    try check(seen.count==JobAdmission.maxPending-withdrawn.count && storm.pending.isEmpty,"starved mixed queue")
}
try adaptiveChecks()
print("PASS: injected pressure, real lane limits, late small vs 20GiB, disk reservations, 1000 submissions, withdrawal and fair draining")
var fairness=JobAdmission();let heavy1=UUID(),heavy2=UUID()
_=fairness.enqueue(heavy1,resource:.io,inputBytes:20<<30,now:0);_=fairness.enqueue(heavy2,resource:.io,inputBytes:20<<30,now:0)
_=fairness.admit(healthy,now:0)
for index in 1...3 {
    let fast=UUID();_=fairness.enqueue(fast,resource:.io,inputBytes:1024,now:0.1*Double(index))
    let grants=fairness.admit(healthy,now:0.1*Double(index)).grants
    try check(grants == [index==3 ? heavy2:fast],"maximum number of overtakes under continuous small arrivals")
    if index<3 {fairness.release(fast)}
}
print("PASS: bulk admission after at most two overtakes under sustained small-job arrivals")

// Continuous competing producers submit 8000 jobs of distinct sizes/resources. This is a
// scheduler throughput/liveness load, not a claim about iPhone file or network throughput.
func mixedLoad() throws {
    let started=ProcessInfo.processInfo.systemUptime
    var a=JobAdmission(), submitted=0,finished=0,clock=0,due:[UUID:Int]=[:],peak=0
    let streams:[JobResource]=[.io,.sign,.network,.deviceInstall]
    while finished<8000 && clock<200000 {
        for id in due.filter({$0.value<=clock}).map(\.key) {a.release(id);due.removeValue(forKey:id);finished+=1}
        for _ in 0..<4 where submitted<8000 {
            let order=submitted,resource=streams[order%4],size:Int64=order%5==0 ? 20<<30:128<<10
            if a.enqueue(UUID(),resource:resource,inputBytes:size,now:Double(clock)/10) {submitted+=1} else {break}
        }
        let pressure = clock%300<60
        let env=JobEnvironment(foreground:!pressure,cores:6,thermal:pressure,lowPower:false,memoryWarning:false,availableMemory:2<<30,freeDisk:5<<30)
        for id in a.admit(env,now:Double(clock)/10).grants {due[id]=clock+((finished%7==0) ? 10:1)}
        peak=max(peak,a.pending.count)
        try check(a.summary(env).activeSign<=1 && a.summary(env).activeDevice<=1,"overlapping exclusive mixed workers")
        clock+=1
    }
    try check(finished==8000 && submitted==8000 && peak<=64,"mixed producer starvation or leaked grant")
    print("PASS: 8000 mixed completions; peak waiters=\(peak), scheduling ticks=\(clock), host test seconds=\(String(format:"%.3f",ProcessInfo.processInfo.systemUptime-started)) (no simulated device throughput claim)")
}
try mixedLoad()
var factual=JobLedger();let importRow=UUID(),nonImport=UUID(),down=UUID()
_=factual.start(.importApp,title:"",stage:"Saving",id:importRow)
_=factual.start(.install,title:"",stage:"Installing",id:nonImport)
_=factual.start(.download,title:"",stage:"Downloading",id:down,systemTransfer:true)
_=factual.progress(importRow,stage:"Saving",current:7,total:8,unit:.items)
let sample=factual.records.first{$0.id==importRow}!
try check(!factual.noteArchiveReuse(nonImport,inflated:1,resumed:0,members:0) && !factual.noteArchiveReuse(down,inflated:1,resumed:0,members:0),"non-import/daemon transfer cannot publish extraction facts")
try check(!factual.noteArchiveReuse(importRow,inflated:.max,resumed:4,members:1) && !factual.noteArchiveReuse(importRow,inflated:UInt64(Int64.max),resumed:1,members:1),"overflow")
try check(!factual.noteArchiveReuse(importRow,inflated:4,resumed:8,members:0),"reuse cannot claim bytes without verified members")
try check(factual.noteArchiveReuse(importRow,inflated:27,resumed:65,members:2),"valid archive facts")
let tagged=factual.records.first{$0.id==importRow}!
try check(tagged.stage==sample.stage && tagged.current==sample.current && tagged.total==sample.total && tagged.updatedAt==sample.updatedAt,"publication distorted speed")
_=factual.end(importRow,status:.succeeded,detail:nil)
try check(!factual.noteArchiveReuse(importRow,inflated:100,resumed:10,members:1),"late native callback overwrote success")
try journal.write(factual.records);try check(try journal.read().first{$0.id==importRow}?.archiveReuse==ArchiveReuseFacts(inflated:27,resumed:65,members:2),"redacted terminal journal dropped facts")
print("PASS: verified archive publication counters persist without changing stage/speed; late, wrong-kind and overflowing samples rejected")
