import Foundation

// Use the production async facade, formatter, state machine, journal and
// private ring; no simulated errors or expected-failure strings in this flow.
enum ArchiveFailureFlow {
	static func run(_ root: URL) async throws {
		let fm = FileManager.default
		let cases: [DiagnosticReason] = [.missingApp, .multipleApps, .packageLayout, .missingInfo,
										 .invalidInfo, .integrityMismatch, .preflightSpace]
		let journal = JobJournal(file: root.appendingPathComponent("journal.json"))
		let logs = JobDiagnostics(root:root.appendingPathComponent("events"), limit: 1_000_000, defaults: nil)
		var ledger = JobLedger()
		for expected in cases {
			let archive = root.appendingPathComponent(expected.rawValue + ".ipa")
			let original = try Data(contentsOf: archive)
			let workspace = root.appendingPathComponent(UUID().uuidString)
			try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
			var observed: Error?
			do {
				if expected == .preflightSpace {
					// Force the *real volume check* to refuse before opening an output file.
					try FeatherArchiveIO.check(FARExtractIPA(archive.path, workspace.path, 0, UInt64.max, nil, nil))
				} else { try await FeatherArchiveIO.extractIPA(at: archive, to: workspace) }
			} catch { observed = error }
			guard let error = observed else { fatalError("accepted invalid ZIP64: " + expected.rawValue) }
			let reason = DiagnosticReason.failure(error)
			precondition(reason == expected, "expected " + expected.rawValue + ", observed " + reason.rawValue)
			let id = UUID()
			ledger.start(.importApp, title: "", stage: "Extracting", id: id)
			ledger.end(id, status: .failed, detail: nil, reason: reason)
			try journal.write(ledger.records)
			let job = try journal.read().first!
			let issue = job.visibleIssue
			precondition(issue?.id == id && issue?.phase == .extracting && issue?.reason == reason)
			precondition(issue?.errorDescription?.isEmpty == false && issue?.recoverySuggestion?.isEmpty == false)
			let local = DiagnosticLocal(archive: archive, error: error)
			logs.record(DiagnosticEvent(.ended, record: job, reason: reason, local: local))
			let record = try await logs.page(DiagnosticFilter(job: id, errorsOnly: true)).first!.event
			precondition(record.local?.domain == .archive && record.local?.code == (error as NSError).code && record.reason == expected)
			let exported = try await logs.export(DiagnosticFilter(job: id, errorsOnly: true), to: root)
			let data = try Data(contentsOf: exported)
			let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
			precondition(json["local"] == nil && json["phase"] as? String == "Extracting" && json["reason"] as? String == expected.rawValue)
			let after = try Data(contentsOf: archive)
			precondition(after == original)
		}
		print("PASS: 7 actual ZIP64 scanner failures → Swift codes → localized issue/next step/phase/UUID → journal → private ring → redacted export; original files unchanged")
	}
}
