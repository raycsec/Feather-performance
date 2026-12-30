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
try check(running.progress(first, stage: "Extract", current: nil, total: nil, unit: .items), "new stage")
try check(running.records[0].current == nil && running.records[0].total == nil, "stage resets counters")
try check(!running.progress(first, stage: "Download", current: 200, total: 200, unit: .bytes), "reject prior stage")
try check(running.start(.install, title: "Other", stage: "Confirmation", id: second), "parallel attempts")
try check(running.end(second, status: .cancelled, detail: nil), "cancel")
try check(!running.end(second, status: .succeeded, detail: nil), "cannot overturn cancellation")
try check(!running.progress(second, stage: "Install", current: 1, total: 2, unit: .items), "ignore late progress")

let journal = JobJournal(file: root.appendingPathComponent("state/jobs.json"))
try check(try journal.read().isEmpty, "no journal yet")
try journal.write(running.records)
try check(try journal.read() == running.records, "atomic round trip")
var relaunched = JobLedger()
relaunched.recover(try journal.read(), message: "Check the result before retrying.")
try check(relaunched.records.map(\.id) == [second, first], "stable newest-first order")
try check(relaunched.records[0].status == .cancelled, "terminal result preserved")
try check(relaunched.records[1].status == .interrupted && relaunched.records[1].stage == "Extract", "recover last safe stage")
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
try check(try journal.read() == relaunched.records, "replaced journal is readable")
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
