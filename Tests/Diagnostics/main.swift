import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct Failed: Error { let test: String }
func check(_ value: @autoclosure () throws -> Bool, _ name: String) throws {
	if try !value() { throw Failed(test: name) }
}
@main struct Suite {
	static func main() async throws {
		let fm = FileManager.default
		let root = fm.temporaryDirectory.appendingPathComponent("diagnostic-tests-" + UUID().uuidString)
		try fm.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? fm.removeItem(at: root) }
		let folder = root.appendingPathComponent("ring")
		let outdir = root.appendingPathComponent("out")
		try fm.createDirectory(at: outdir, withIntermediateDirectories: true)
		let explicitSecret = "PRIVATE-TOKEN-DO-NOT-PERSIST"
		let privateError = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteOutOfSpace.rawValue,
			userInfo: [NSLocalizedDescriptionKey: explicitSecret])
		try check(DiagnosticReason.failure(privateError) == .diskFull, "typed cause without copying error text")
		let withheld = JobIssue(reason:.cloneCopyPermission)
		try check(DiagnosticReason.failure(withheld) == .cloneCopyPermission, "copy authorization survives typed worker failure")
		try check(DiagnosticReason.failure(NSError(domain:NSPOSIXErrorDomain,code:Int(ENOSPC))) == .diskFull,
		          "actual runtime ENOSPC remains disk full")
		try check(DiagnosticReason.failure(JobIssue(reason:.preflightSpace)) == .preflightSpace,
		          "actual preflight capacity remains a separate reason")
		try check(withheld.reason.nextStep != nil && withheld.reason.summary != DiagnosticReason.diskFull.summary,
		          "copy authorization has distinct actionable localized text")
		let a = UUID(), b = UUID()
		func job(_ id: UUID, phase: String, status: JobStatus) -> JobRecord {
			JobRecord(id: id, kind: .download, title: "https://fixture.invalid/path?key=" + explicitSecret,
				startedAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 30),
				stage: phase, status: status, current: 125, total: 1000, unit: .bytes,
				detail: "/private/identity.p12?credential=" + explicitSecret, awaitingSystemTransfer: true)
		}
		let good = job(a, phase: "Downloading", status: .running)

        // A fully received download can fail before the first replay byte. These are
        // separate counters on the same persisted operation, not contradictory network progress.
        do {
            var ledger=JobLedger()
            let id=UUID()
            try check(ledger.start(.download,title:"Test",stage:"Downloading",id:id,systemTransfer:true),"start received test")
            try check(!ledger.parkInbox(id,generation:1,receivedBytes:999) && ledger.records[0].receivedPackageBytes==nil,"stale receipt cannot record bytes")
            try check(ledger.parkInbox(id,generation:0,receivedBytes:36883655),"record verified body")
            let db=JobJournal(file:root.appendingPathComponent("receipt-history.json"))
            try db.writeDurably(ledger.records)
            try check(try db.read().first?.receivedPackageBytes==36883655,"survive first handoff")
            try check(ledger.restoreInbox(id,trigger:.scheduled,generation:0,receivedBytes:36883655),"restore real count")
            try check(ledger.progress(id,stage:TaskPhase.streamingImport.rawValue,current:0,total:nil,unit:.bytes),"explicit zero replay")
            let e=NSError(domain:"Feather.ArchiveIO",code:1,userInfo:["FeatherArchivePart":"extraField","FeatherArchiveOffset":NSNumber(value:Int64(1)<<33),"FeatherArchiveMember":"Payload/Fixture.app/Info.plist",NSLocalizedDescriptionKey:explicitSecret])
            let detail=DiagnosticLocal(error:e), loc=detail.archiveRead
            try check(loc?.part == .extraField && loc?.offset == Int64(1)<<33 && detail.relativePath=="Payload/Fixture.app/Info.plist","actual observed byte position not ordinal")
            try check(ledger.end(id,status:.failed,detail:nil,reason:.invalidArchive,archiveRead:loc),"save fail")
            try db.writeDurably(ledger.records);let saved=try db.read()[0]
            try check(saved.visibleIssue?.archiveRead==loc && saved.current==0 && saved.receivedPackageBytes==36883655 && saved.total==nil,"restart preserves real receipt, observed stage, archive location")
            let event=DiagnosticEvent(.ended,record:saved,local:detail)
            var share=event; share.local=nil
            let shared=String(decoding:try JSONEncoder().encode(share),as:UTF8.self)
            try check(event.receivedPackageBytes==36883655 && !shared.contains("Info.plist") && !shared.contains(explicitSecret),"default share omits archive member and arbitrary text")
            for member in ["/root/outer.ipa","Payload/Fixture.app/../x","Payload/Fixture.app/?token=secret","Payload/Fixture.app/id.p12"] {
                let e=NSError(domain:"Feather.ArchiveIO",code:1,userInfo:["FeatherArchivePart":"localHeader","FeatherArchiveMember":member])
                try check(DiagnosticLocal(error:e).relativePath==nil,"reject unsafe member")
            }
            for n in [NSNumber(value:-1),NSNumber(value:1.5),NSNumber(value:true)] {
                let e=NSError(domain:"Feather.ArchiveIO",code:1,userInfo:["FeatherArchivePart":"centralHeader","FeatherArchiveOffset":n])
                try check(DiagnosticLocal(error:e).archiveRead?.offset==nil,"unknown offset stays absent")
            }
            try check(DiagnosticLocal(error:NSError(domain:"other",code:1,userInfo:e.userInfo)).archiveRead==nil,"no inference from error text or foreign domain")
            try check(DiagnosticLocal(error:NSError(domain:"Feather.ArchiveIO",code:1,userInfo:[:])).archiveRead==nil,"no invented failure location")
        }
		let sample = DiagnosticEvent(.sample, record: good, rate: 5)
		let bytes = TaskWords.format("%@ bytes", "\(Int64(125).formatted()) / \(Int64(1000).formatted())")
		try check(sample.displayMeasurement == bytes + " · " + TaskWords.percent(0.125), "exact measured counts and one-decimal percent")
		let rate = 5.0.formatted(.number.precision(.fractionLength(1)))
		try check(sample.displayRate == TaskWords.format("%@/s", TaskWords.format("%@ bytes", rate)), "byte rate retains unit")
		var unknown = good
		unknown.total = nil
		try check(DiagnosticEvent(.sample, record: unknown).displayMeasurement == TaskWords.format("%@ bytes", Int64(125).formatted()),
		          "unknown denominator shows measured bytes only")
		unknown.unit = .percent
		let noScale = DiagnosticEvent(.sample, record: unknown, rate: 5)
		try check(noScale.displayMeasurement == nil && noScale.displayRate == nil, "no invented percent or mislabeled byte rate")
		unknown.current = nil
		try check(DiagnosticEvent(.sample, record: unknown).displayMeasurement == nil, "no amount for missing numerator")
		let bad = job(b, phase: explicitSecret, status: .failed)
		var counted=good
		counted.archiveReuse=ArchiveReuseFacts(inflated:271,resumed:95,members:3)
		let factsEvent=DiagnosticEvent(.archiveFacts,record:counted), encoded=try JSONEncoder().encode(factsEvent)
		let durableFacts=try JSONDecoder().decode(DiagnosticEvent.self,from:encoded)
		try check(durableFacts.archiveReuse==counted.archiveReuse && durableFacts.unitsPerSecond==nil && durableFacts.current==good.current,
		          "archive facts never masquerade as transfer speed")
		try check(!String(decoding:encoded,as:UTF8.self).contains(explicitSecret),"facts carried filename/secret")
		try check(DiagnosticEvent(.sample,record:counted,rate:7).archiveReuse==nil,"facts should not repeat on per-byte samples")
		let ring = DiagnosticRing(root: folder, limit: 5_000_000)
		try ring.append([DiagnosticEvent(.started, record: good)])
		// Real fsync/rename and bounded segment rollover; no byte-count model.
		for _ in 0..<90 {
			let events = (0..<110).map { $0 % 3 == 0
				? DiagnosticEvent(.ended, record: bad, reason: .workerFailed)
				: DiagnosticEvent(.sample, record: good, rate: 10) }
			try ring.append(events)
		}
		let large = try ring.summary()
		try check(large.files > 15 && large.usedBytes <= large.limitBytes, "large budget in force")
		try ring.resize(1_000_000)
		let small = try ring.summary()
		try check(small.files <= 13 && small.usedBytes <= 1_000_000 && small.usedBytes < large.usedBytes, "decrease evicts real files")
		let actual = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
		let measured = try actual.reduce(Int64(0)) { result, url in
			var st = stat(); try check(lstat(url.path, &st) == 0, "stat")
			let bytes = try Data(contentsOf: url)
			try check(bytes.count <= DiagnosticRing.segmentBytes && bytes.last == 10, "bounded complete segments")
			try check(!String(decoding: bytes, as: UTF8.self).contains(explicitSecret), "no raw field in storage")
			return result + Int64(st.st_blocks) * 512
		}
		try check(measured == small.usedBytes, "summary uses disk allocation")
		let all = DiagnosticFilter(), errors = DiagnosticFilter(job: b, errorsOnly: true)
		let page = try ring.page(errors, before: nil, count: 15)
		try check(page.count == 15 && page.allSatisfy { $0.event.job == b && $0.event.isError && $0.event.phase == nil }, "typed error/task filtering")
		let next = try ring.page(errors, before: page.last!.cursor, count: 15)
		try check(Set(page.map(\.id)).isDisjoint(with: Set(next.map(\.id))), "stable cursor pagination")
		let exporter = JobDiagnostics(root: folder, limit: 1_000_000, defaults: nil)
		let exported = try await exporter.export(errors, to: outdir)
		let data = try Data(contentsOf: exported)
		let records = data.split(separator: 10)
		try check(records.count >= 15 && !String(decoding: data, as: UTF8.self).contains(explicitSecret), "filtered export")
		for line in records {
			let obj = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
			try check(obj?["reason"] as? String == DiagnosticReason.workerFailed.rawValue, "no partial JSON")
		}
		try ring.clear(errors)
		try check(try ring.page(errors, before: nil, count: 1).isEmpty && !ring.page(all, before: nil, count: 1).isEmpty, "selective clear")
		try Data("partial interrupted temporary write".utf8).write(to: folder.appendingPathComponent(".pending"))
		let relaunched = DiagnosticRing(root: folder, limit: 1_000_000)
		try relaunched.open()
		try check(!fm.fileExists(atPath: folder.appendingPathComponent(".pending").path), "crash temp removed")
		try relaunched.clear(all)
		try check(try relaunched.summary().usedBytes == 0, "explicit clear returns allocation")

        // Repeated absent-job queries build bounded negative hints. Replacing a
        // tail, changing an equal-length file and selective erasure must not
        // reuse an obsolete exclusion. Snapshot cursors cannot cross erasure.
        let indexedRoot = root.appendingPathComponent("indexed")
        let indexed = DiagnosticRing(root:indexedRoot,limit:1_000_000)
        try indexed.append([DiagnosticEvent(.started,record:good)])
        let noB = DiagnosticFilter(job:b, errorsOnly:false)
        try check(try indexed.page(all,before:nil,count:1).first?.event.job == a, "positive page candidate")
        try check(try indexed.page(all,before:nil,count:1).first?.event.job == a, "stable positive page")
        try check(try indexed.page(noB,before:nil,count:1).isEmpty, "trained negative hint")
        try check(try indexed.page(noB,before:nil,count:1).isEmpty, "reused negative hint")
        let segmentURL = try fm.contentsOfDirectory(at:indexedRoot,includingPropertiesForKeys:nil)[0]
        let source = try String(contentsOf:segmentURL,encoding:.utf8)
        let replacement = source.replacingOccurrences(of:a.uuidString,with:b.uuidString)
        try check(replacement != source && replacement.utf8.count == source.utf8.count,"same-length external replacement fixture")
        try Data(replacement.utf8).write(to:segmentURL,options:.atomic)
        try check(try indexed.page(all,before:nil,count:1).first?.event.job == b, "positive cache cannot expose a replaced generation")
        try check(try indexed.page(noB,before:nil,count:1).first?.event.job == b, "never hide matches after atomic replacement")
        // Use another writer instance after replacing the file outside the ring.
        let changed = DiagnosticRing(root:indexedRoot, limit:1_000_000)
        try check(try changed.page(DiagnosticFilter(job:a),before:nil,count:1).isEmpty,"fresh writer baseline")
        try changed.append([DiagnosticEvent(.started,record:good)])
        try check(try changed.page(DiagnosticFilter(job:a),before:nil,count:1).count == 1,"tail append invalidates prior facts")
        let plan = try changed.exportPlan()
        try changed.clear(noB)
        do {
            _ = try changed.pageChunk(plan.segments[0],plan:plan,filter:all,before:nil,count:1)
            throw Failed(test:"erased snapshot used")
        } catch DiagnosticError.outputConflict {}
        let cancelledStore = JobDiagnostics(root:indexedRoot,limit:1_000_000,defaults:nil)
        let cancelledQuery = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await cancelledStore.page(all)
        }
        cancelledQuery.cancel()
        do { _ = try await cancelledQuery.value; throw Failed(test:"cancelled lookup ran") }
        catch is CancellationError {}
        print("PASS: bounded query plan, negative-hint generation invalidation, clear and cancellation barriers")

		// Concurrent producers/readers share the actual serialized sink, not a test double.
		let asyncStore = JobDiagnostics(root: root.appendingPathComponent("parallel"), limit: 1_000_000, defaults: nil)
		await withTaskGroup(of: Void.self) { group in
			for _ in 0..<8 {
				group.addTask {
					for _ in 0..<15 { asyncStore.record(DiagnosticEvent(.phase, record: good)) }
					_ = await asyncStore.summary()
				}
			}
		}
		let concurrentRows = try await asyncStore.page(all, count: 250)
		try check(concurrentRows.count == 120 && Set(concurrentRows.map(\.id)).count == 120, "parallel lifecycle events unique/complete")
		let blocked = root.appendingPathComponent("block")
		try Data("not a directory".utf8).write(to: blocked)
		let unavailable = JobDiagnostics(root: blocked.appendingPathComponent("no"), limit: nil, defaults: nil)
		unavailable.record(DiagnosticEvent(.started, record: good))
		let error = await unavailable.summary()
		try check(!error.available && error.dropped > 0, "failure visible, no worker error or spinning")

		// A newer/foreign JSON field in a committed record MUST NOT be copied into a share.
		let unknownRoot = root.appendingPathComponent("future-format")
		let fresh = DiagnosticRing(root: unknownRoot, limit: 1_000_000)
		try fresh.append([DiagnosticEvent(.phase, record: good)])
		let segment = try fm.contentsOfDirectory(at: unknownRoot, includingPropertiesForKeys: nil)[0]
		var obj = try JSONSerialization.jsonObject(with: Data(contentsOf: segment)) as! [String: Any]
		obj["futureField"] = explicitSecret
		var alien = try JSONSerialization.data(withJSONObject: obj)
		alien.append(10); try alien.write(to: segment)
		let safeFile = try await JobDiagnostics(root: unknownRoot, limit: nil, defaults: nil).export(all, to: outdir)
		try check(!String(decoding: try Data(contentsOf: safeFile), as: UTF8.self).contains(explicitSecret), "export whitelist strips unknown fields")

		// Retain legitimate local troubleshooting information (not raw URL/error text).
		let named = root.appendingPathComponent("Builds/My Demo.ipa")
		let detail = DiagnosticLocal(archive: named, bundleID: "org.example.MyDemo", error: privateError)
		try check(detail.archive == "My Demo.ipa" && detail.relativePath == "Builds/My Demo.ipa" &&
			detail.bundleID == "org.example.MyDemo" && detail.domain == .cocoa && detail.code == CocoaError.fileWriteOutOfSpace.rawValue,
			"normal local details retained")
		let zipDetail = DiagnosticLocal(archive: root.appendingPathComponent("Builds/Unsigned.ZIP"))
		try check(zipDetail.archive == "Unsigned.ZIP" && zipDetail.relativePath == "Builds/Unsigned.ZIP",
			"bare ZIP picker input retains safe diagnostic context")
		for url in [URL(string: "https://example.invalid/app.ipa?token=raw")!, URL(string: "file:///tmp/app.ipa?token=raw")!,
			URL(fileURLWithPath: "/tmp/Bearer SECRET.ipa"), URL(fileURLWithPath: "/tmp/secret.zip"), URL(fileURLWithPath: "/tmp/identity.p12")] {
			try check(DiagnosticLocal(archive: url).isEmpty, "reject URLs, credentials and non-package files")
		}
		let rich = JobDiagnostics(root: root.appendingPathComponent("rich"), limit: 1_000_000, defaults: nil)
		rich.record(DiagnosticEvent(.ended, record: good, reason: .diskFull, local: detail))
		let localRows = try await rich.page(all)
		try check(localRows.first?.event.local == detail, "private log round trip")
		for full in [false, true] {
			let url = try await rich.export(all, to: outdir, includeLocal: full)
			let data = try Data(contentsOf: url)
			let exported = try JSONSerialization.jsonObject(with: data) as! [String: Any]
			try check((exported["local"] != nil) == full && !String(decoding:data,as:UTF8.self).contains(explicitSecret), "private-by-default sharing")
		}

		// Exercise the real NSError-domain contract (unknown source messages do not
		// imply OS rejection). These are local checks, never device attestations.
		let eligibilityStore = JobDiagnostics(root: root.appendingPathComponent("eligibility"), limit: 1_000_000, defaults: nil)
		for (code, expected) in [(1, DiagnosticReason.signatureNotDetected), (2, .signingExpired), (3, .signingRevoked)] {
			let error = NSError(domain: "Feather.InstallEligibility", code: code, userInfo: [NSLocalizedDescriptionKey: explicitSecret])
			let reason = DiagnosticReason.failure(error)
			let id = UUID()
			var attempt = JobLedger()
			attempt.start(.install, title: "", stage: "Preparing", id: id)
			attempt.end(id, status: .failed, detail: nil, reason: reason)
			let job = attempt.records[0]
			try check(job.visibleIssue?.id == id && job.visibleIssue?.phase == .preparing && reason == expected &&
				reason != .systemRejected && job.fraction == nil && reason.nextStep != nil, "unsubmitted signing eligibility; no invented delivery or progress")
			eligibilityStore.record(DiagnosticEvent(.ended, record: job, reason: reason, local: DiagnosticLocal(error: error)))
			let f = DiagnosticFilter(job: id, errorsOnly: true)
			let recorded = try await eligibilityStore.page(f).first?.event
			try check(recorded?.local?.domain == .eligibility && recorded?.local?.code == code, "actual local eligibility code on disk")
			let url = try await eligibilityStore.export(f, to: outdir)
			let exported = try String(contentsOf: url, encoding: .utf8)
			try check(exported.contains(expected.rawValue) && !exported.contains("Feather.InstallEligibility") &&
				!exported.contains(explicitSecret), "redacted pre-submission export")
		}
		try check(DiagnosticReason.failure(NSError(domain: "unknown", code: 3)) == .workerFailed, "never infer revocation from an unrelated code")
		print("PASS: pre-submission unsigned, expired, revoked reasons remained distinct from a system refusal")

		let journal = JobJournal(file: root.appendingPathComponent("jobs.json"))
		struct Legacy: Encodable { let version = 1; let jobs: [JobRecord] }
		try JSONEncoder().encode(Legacy(jobs: [bad])).write(to: journal.file)
		let recovered = try journal.read()
		let redacted = String(decoding: try Data(contentsOf: journal.file), as: UTF8.self)
		try check(!redacted.contains(explicitSecret) && recovered.first?.id == b &&
			recovered.first?.total == 1000 && recovered.first?.awaitingSystemTransfer == true, "legacy privacy migration preserves transfer identity")
		var failedJob = bad; failedJob.terminalReason = .multipleApps
		try journal.write([failedJob])
		try check(try journal.read().first?.terminalReason == .multipleApps, "fixed failure code survives restart")
		print("PASS: private filename/locator/bundle/system code; redacted and explicit detailed exports; typed recovery")
		print("PASS: disk quota/resize/allocation, atomic recovery, parallel events, filtering/pagination/export/clear, private-field exclusion and unavailable storage")
	}
}
