import Foundation

// Runs on a Swift host without ActivityKit, signing identities, or device data.
let sample = UUID()
func record(_ stage: String, _ current: Int64?, _ total: Int64?, kind: JobKind = .importApp) -> JobRecord {
	JobRecord(id: sample, kind: kind, title: "private-package.ipa", startedAt: Date(),
		updatedAt: Date(), stage: stage, current: current, total: total, unit: .bytes,
		detail: "private-certificate.p12")
}

let measured = record("Extracting", 1, 8).publicState(activeCount: 2)
precondition(measured.phase == .extracting && measured.fraction == 0.125)
let expected = 0.125.formatted(.percent.precision(.fractionLength(1)))
precondition(measured.percent == expected && measured.additionalCountLabel != nil)
let half = record("Reading", 1, 2).publicState(activeCount: 1)
precondition(half.percent == 0.5.formatted(.percent.precision(.fractionLength(1))))
for (done, total): (Int64?, Int64?) in [(nil, nil), (8, nil), (0, 0), (-1, 5), (5, 2)] {
	precondition(record("Reading", done, total).publicState(activeCount: 1).percent == nil)
}
let unknown = record("Reading", 12000, nil).publicState(activeCount: 1)
precondition(unknown.measurement != nil && unknown.additionalCountLabel == nil)

var job = record("private-stage-with-filename", 100, 100)
let payload = job.publicState(activeCount: 1)
precondition(payload.phase == nil)
let text = String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)
precondition(!text.contains("private-") && !text.contains(sample.uuidString))

for (status, phase): (JobStatus, TaskPhase) in [(.succeeded, .completed), (.failed, .failed), (.cancelled, .cancelled), (.interrupted, .interrupted)] {
	job.status = status
	precondition(job.publicState(activeCount: 0).phase == phase)
}
job.status = .handedOff
job.stage = "Sending package"
precondition(job.publicState(activeCount: 0).phase == .handedOff)
print("PASS: task presentation, stage measurement, terminal state and lock-screen redaction")

var transfer = record("Downloading", 0, 200)
var window = JobPaceWindow(job: transfer)
for sample in 0...3 {
	transfer.current = Int64(sample * 10)
	window.record(transfer, at: Double(sample))
	if sample < 3 { precondition(window.estimate(for: transfer, at: Double(sample)) == nil) }
}
precondition(window.estimate(for: transfer, at: 3)?.unitsPerSecond == 10)
precondition(window.estimate(for: transfer, at: 3)?.remainingSeconds == 17)
precondition(window.estimate(for: transfer, at: 9) == nil, "Stalled measurements must expire")
transfer.current = 99
window.record(transfer, at: 4)
precondition(window.estimate(for: transfer, at: 4) == nil, "Do not extrapolate bursty data")
transfer.stage = "Extracting"
window.record(transfer, at: 4.1)
precondition(window.estimate(for: transfer, at: 4.1) == nil, "Never forecast a new stage from an old rate")
transfer.total = nil
for n in 1...6 {
	transfer.current = Int64(100 + n)
	window.record(transfer, at: Double(5 + n))
}
let rateOnly = window.estimate(for: transfer, at: 11)
precondition(rateOnly?.unitsPerSecond == 1 && rateOnly?.remainingSeconds == nil)
var noLength = transfer.publicState(activeCount: 1); noLength.estimate = rateOnly
precondition(noLength.sampleSpeed != nil && noLength.sampleETA == nil && noLength.percent == nil)
let roundTrip = try JSONDecoder().decode(PublicTaskState.self, from: JSONEncoder().encode(noLength))
precondition(roundTrip == noLength)
precondition(window.estimate(for: transfer, at: 16) == nil, "Unknown-length throughput expires too")
transfer.unit = .percent
for i in 0...5 {
    transfer.current = Int64(200 + i)
    window.record(transfer, at: Double(i+20))
}
precondition(window.estimate(for: transfer, at: 25) == nil, "No percent rate without scale")
print("PASS: pace warmup, measured units/second, phase ETA, bursts, stall and reset")

// Two preflight activities must never be advertised as a completed import or OS install.
let inspectionID=UUID(), preparationID=UUID(), deviceID=UUID()
var jobs=JobLedger()
precondition(jobs.start(.importApp,title:"",stage:TaskPhase.inspectingFolder.rawValue,id:inspectionID,presentationPurpose:.folderInspection))
precondition(jobs.progress(inspectionID,stage:TaskPhase.inspectingFolder.rawValue,current:129,total:nil,unit:.items))
var inspection=jobs.records.first!; let observed=inspection.publicState(activeCount:1)
precondition(observed.operation == .inspectFolder && observed.phase == .inspectingFolder && observed.current==129 && observed.percent==nil)
precondition(jobs.end(inspectionID,status:.interrupted,detail:nil))
precondition(!jobs.progress(inspectionID,stage:TaskPhase.inspectingFolder.rawValue,current:512,total:512,unit:.items))
precondition(jobs.start(.install,title:"",stage:TaskPhase.packaging.rawValue,id:preparationID,presentationPurpose:.packagePreparation))
precondition(jobs.end(preparationID,status:.succeeded,detail:nil))
let built=jobs.records.first!.publicState(activeCount:0)
precondition(built.operation == .packagePreparation && built.phase == .completed)
precondition(jobs.start(.install,title:"",stage:TaskPhase.waiting.rawValue,id:deviceID))
let pending=jobs.records.first!.publicState(activeCount:1)
precondition(pending.operation == .install && pending.phase == .waiting && pending.fraction==nil)
precondition(jobs.end(deviceID,status:.handedOff,detail:nil))
precondition(jobs.records.first!.publicState(activeCount:0).phase == .handedOff)
let safe=JobJournal.redacted(inspection),pack=try JSONEncoder().encode(safe)
var originalObject=try JSONSerialization.jsonObject(with:pack) as! [String:Any]
precondition(originalObject["kind"] as? String == "importApp" && originalObject["presentationPurpose"] as? String == "folderInspection")
originalObject.removeValue(forKey:"presentationPurpose")
let legacyData=try JSONSerialization.data(withJSONObject:originalObject)
let legacyRecord=try JSONDecoder().decode(JobRecord.self,from:legacyData)
precondition(legacyRecord.publicState(activeCount:0).operation == .importApp)
precondition(JobKind.sign.publicOperation(.packagePreparation) == .sign)
print("PASS: factual inventory without denominator, separate preparation/confirmation/handoff and backwards-readable journal kinds")

// Exercise the same scheduler used by the ActivityKit driver, not a parallel model.
var selection = JobActivitySelection()
let first=UUID(), second=UUID()
var ledger=JobLedger()
precondition(ledger.start(.importApp,title:"private/input",stage:TaskPhase.extracting.rawValue,id:first))
precondition(ledger.start(.export,title:"private-output",stage:TaskPhase.packaging.rawValue,id:second))
func expectWait(_ choice:JobActivitySelection.Choice, _ expected:TimeInterval) {
    guard case let .wait(value)=choice else {fatalError("missing grant handoff window")}
    precondition(abs(value-expected) < 0.0001)
}
func expectShow(_ choice:JobActivitySelection.Choice, _ expected:UUID, _ active:Int) {
    guard case let .show(job,count)=choice else {fatalError("no eligible presentation")}
    precondition(job.id==expected && count==active)
}
// Do not hide a system-requested job forever; integration must not treat
// successful submit as a delivered grant. Takeover changes eligibility only
// for the exact granted job, preserving the primary until actual handoff.
expectWait(selection.select(ledger.records,modes:[first:.requested],primary:nil,ownsActivity:false,now:1),1)
expectWait(selection.select(ledger.records,modes:[first:.requested],primary:nil,ownsActivity:false,now:1.75),0.25)
expectShow(selection.select(ledger.records,modes:[first:.requested],primary:nil,ownsActivity:false,now:2), first,2)
expectShow(selection.select(ledger.records,modes:[first:.requested],primary:first,ownsActivity:true,now:2.1),first,2)
expectShow(selection.select(ledger.records,modes:[first:.continued,second:.requested],primary:first,ownsActivity:true,now:3),second,1)
guard case .idle=selection.select(ledger.records,modes:[first:.continued,second:.continued],primary:first,ownsActivity:true,now:4) else {fatalError("duplicate custom presentation for granted jobs")}
for mode: JobExecutionMode in [.finite,.foreground,.scheduled] {
    expectShow(selection.select(ledger.records,modes:[first:mode],primary:first,ownsActivity:false,now:5),first,2)
}
let terminal: [(JobStatus,TaskPhase,String)] = [(.succeeded,.completed,"checkmark.circle"),(.failed,.failed,"exclamationmark.circle"),(.cancelled,.cancelled,"xmark.circle"),(.interrupted,.interrupted,"pause.circle"),(.handedOff,.handedOff,"arrow.up.forward.circle")]
for (status,phase,symbol) in terminal {
    var finished=record(TaskPhase.sendingPackage.rawValue,100,100,kind:.install)
    finished.status=status
    let actual=finished.publicState(activeCount:2)
    precondition(actual.fraction==1) // The historical last stage count remains intact.
    guard let display=actual.terminalActivitySnapshot() else {fatalError("missing terminal message")}
    precondition(display.phase==phase && display.terminalSymbol==symbol && display.activeCount==0)
    precondition(display.measurement==nil && display.percent==nil && display.sampleETA==nil && display.sampleSpeed==nil)
}
precondition(unknown.terminalActivitySnapshot()==nil)
print("PASS: real selection policy, pending/granted ownership, concurrent primary changes and five truthful final snapshots")

// Staleness is tied to the last measured change, never to another job's re-render.
let staleEpoch=Date(timeIntervalSince1970:1000), tracked=UUID()
var observations=JobLedger()
precondition(observations.start(.download,title:"",stage:TaskPhase.downloading.rawValue,id:tracked,now:staleEpoch))
precondition(observations.progress(tracked,stage:TaskPhase.downloading.rawValue,current:64,total:256,unit:.bytes,now:staleEpoch))
let liveRow=observations.records[0], originalObservation=liveRow.publicState(activeCount:1)
let rerendered=liveRow.publicState(activeCount:9)
precondition(originalObservation.staleDeadline==staleEpoch.addingTimeInterval(15) && rerendered.staleDeadline==originalObservation.staleDeadline)
precondition(originalObservation.displaySnapshot(at:staleEpoch.addingTimeInterval(14)).fraction==0.25)
let waitingSnapshot=originalObservation.displaySnapshot(at:staleEpoch.addingTimeInterval(15))
precondition(waitingSnapshot.phase == .awaitingUpdate && waitingSnapshot.percent==nil && waitingSnapshot.sampleSpeed==nil)
precondition(observations.records[0].status == .running && observations.records[0].current==64)
precondition(observations.progress(tracked,stage:TaskPhase.downloading.rawValue,current:65,total:256,unit:.bytes,now:staleEpoch.addingTimeInterval(20)))
precondition(observations.records[0].publicState(activeCount:1).displaySnapshot(at:staleEpoch.addingTimeInterval(21)).current==65)
precondition(observations.progress(tracked,stage:TaskPhase.waitingNetwork.rawValue,current:nil,total:nil,unit:.items,now:staleEpoch.addingTimeInterval(22)))
let explicitWait=observations.records[0].publicState(activeCount:1)
precondition(explicitWait.displaySnapshot(at:staleEpoch.addingTimeInterval(500)).phase == .waitingNetwork)
precondition(observations.end(tracked,status:.interrupted,detail:nil))
precondition(observations.records[0].publicState(activeCount:0).staleDeadline==nil)
print("PASS: multi-job re-render does not renew stale data, stale projection is not an operation failure, real samples restore freshness, waiting and terminal stay truthful")

var unfamiliar=originalObject
unfamiliar["presentationPurpose"]="unknown-future-display-label"
let futureJob=try JSONDecoder().decode(JobRecord.self,from:JSONSerialization.data(withJSONObject:unfamiliar))
precondition(JobJournal.redacted(futureJob).presentationPurpose==nil && futureJob.publicState(activeCount:0).operation == .importApp)

// Cross-launch association: the ONLY reusable input is the matching active,
// same-generation OS transfer, after the real job ledger has accepted it.
let transferID=UUID(), epoch=Date(timeIntervalSinceReferenceDate:600)
var original=JobLedger()
precondition(original.start(.download,title:"private/user.ipa",stage:"Downloading",id:transferID,systemTransfer:true,now:epoch))
let link=JobActivityLink(activity:"opaque-system-presentation.1",job:JobActivityKey(original.records[0]))
var newSession=JobLedger()
newSession.recover(original.records,message:"interrupted",now:epoch.addingTimeInterval(1))
func decide(_ row:JobRecord?,_ proof:[UUID:Int]?,live:Bool=true,permitted:Bool=true,grant:Bool=false,wait:Bool=true)->JobActivityRecovery.Decision {
    JobActivityRecovery.decide(link:link,job:row,live:live,publicState:original.records[0].publicState(activeCount:1),permitted:permitted,systemOwns:grant,matched:proof,mayWait:wait)
}
precondition(decide(newSession.records[0],nil) == .waitForInventory)
precondition(decide(newSession.records[0],nil,wait:false) == .suppressSameAttempt)
precondition(decide(newSession.records[0],[transferID:0]) == .suppressSameAttempt) // interrupted row is not live
precondition(newSession.restoreTransfer(transferID,now:epoch.addingTimeInterval(2)))
let proven = newSession.records[0]
precondition(decide(proven,[transferID:0]) == .adopt)
let unrelatedDisplay=record("Downloading",4,50,kind:.download).publicState(activeCount:1)
precondition(JobActivityRecovery.decide(link:link,job:proven,live:true,publicState:unrelatedDisplay,permitted:true,systemOwns:false,matched:[transferID:0],mayWait:false) == .suppressSameAttempt)

precondition(decide(proven,[transferID:1]) == .suppressSameAttempt)
precondition(decide(proven,[UUID():0]) == .suppressSameAttempt)
precondition(decide(proven,[transferID:0],live:false) == .suppressSameAttempt)
precondition(decide(proven,[transferID:0],permitted:false) == .suppressSameAttempt)
precondition(decide(proven,[transferID:0],grant:true) == .endSilently)
precondition(decide(nil,[transferID:0]) == .endSilently)
var altered = proven; altered.downloadRetryCount=1
precondition(decide(altered,[transferID:1]) == .suppressSameAttempt)
precondition(decide(record("Reading",1,2),[transferID:0]) == .endSilently)
for outcome:JobStatus in [.succeeded,.cancelled,.failed,.handedOff] {
    var row=proven;row.status=outcome
    precondition(decide(row,[transferID:0]) == .endFinal)
}
var cpu=proven;cpu.awaitingSystemTransfer=nil
precondition(decide(cpu,[transferID:0]) == .suppressSameAttempt)
var silenced=JobActivityBindings();silenced.avoidRestart(transferID)
silenced.prune([proven]);precondition(!silenced.permits(transferID))
for _ in 0..<20{silenced.avoidRestart(UUID())}
precondition(silenced.silentUntilIdle && silenced.silent.count<=16)
silenced.prune([proven]);precondition(!silenced.permits(UUID()))
silenced.prune([]);precondition(silenced.permits(transferID))

let scratch=FileManager.default.temporaryDirectory.appendingPathComponent("feather-activity-bind-"+UUID().uuidString)
defer {try? FileManager.default.removeItem(at:scratch)}
let path=scratch.appendingPathComponent("link.json")
let disk=JobActivityBindingStore(path)
let empty=try await disk.read();precondition(empty.current==nil)
var saved=JobActivityBindings();saved.current=link;try await disk.save(saved)
let read=try await disk.read();precondition(read==saved)
let body=String(decoding:try Data(contentsOf:path),as:UTF8.self)
precondition(!body.contains("private/") && !body.contains("Downloading"))
let publicBytes=String(decoding:try JSONEncoder().encode(proven.publicState(activeCount:1)),as:UTF8.self)
precondition(!publicBytes.contains(transferID.uuidString) && !publicBytes.contains(link.activity))
var detached=saved;detached.current=nil;try await disk.save(detached)
let switching=try await disk.read();precondition(switching.current==nil) // crash between public owner changes
try Data(repeating:7,count:9000).write(to:path)
do {_ = try await disk.read(); fatalError("oversized private binding accepted")}catch {}
let preservedSize=try Data(contentsOf:path).count;precondition(preservedSize==9000)
let other=scratch.appendingPathComponent("other");try Data(body.utf8).write(to:other)
try FileManager.default.removeItem(at:path)
try FileManager.default.createSymbolicLink(at:path,withDestinationURL:other)
do { _ = try await disk.read();fatalError("symlink binding accepted") }catch {}
print("PASS: bounded private binding storage, no IDs in widget data, actual ledger recovery plus exact OS transfer evidence, missing/dismissal/denial/mismatched generation and no automatic re-creation")
