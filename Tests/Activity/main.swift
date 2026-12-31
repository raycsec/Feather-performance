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
