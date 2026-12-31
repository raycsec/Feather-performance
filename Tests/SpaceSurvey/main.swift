import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private struct Failure: Error {}
private func check(_ condition: Bool, _ why: String) throws {
	if !condition { print("FAIL:", why); throw Failure() }
}
private let fm = FileManager.default
private func write(_ path: URL, count: Int) throws {
	try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
	try Data(repeating: 0xA3, count: count).write(to: path)
}
private func allocation(_ path: URL) throws -> UInt64 {
	var s = stat(); guard lstat(path.path, &s) == 0 else { throw Failure() }
	return UInt64(s.st_blocks)*512
}

@main enum Main {
	static func main() async throws {
		let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
		try check(NetworkImageBudget.clamped(-1)==500 && NetworkImageBudget.clamped(128)==128,"bounded persistent image budget")
        try check(NetworkImageBudget.privateLimit(64)+8*1024*1024==64*1024*1024,"public and private disk budget do not add")
        let selected=URLCache(memoryCapacity:1<<20,diskCapacity:0,diskPath:nil),unselected=URLCache(memoryCapacity:1<<20,diskCapacity:0,diskPath:nil)
        let request=URLRequest(url:URL(string:"https://fixture.invalid/test")!)
        let cached=CachedURLResponse(response:URLResponse(url:request.url!,mimeType:"text/plain",expectedContentLength:3,textEncodingName:nil),data:Data([1,2,3]))
        for provider in [selected,unselected]{provider.storeCachedResponse(cached,for:request)}
        ResponseCacheCleanup.clear(selected)
        try check(selected.cachedResponse(for:request)==nil && unselected.cachedResponse(for:request)?.data==cached.data,"only the selected HTTP cache is cleared")
        let docs = base.appendingPathComponent("Documents"), support = base.appendingPathComponent("Support"), tmp = base.appendingPathComponent("tmp")
		for root in [docs,support,tmp] { try fm.createDirectory(at: root, withIntermediateDirectories: true) }
		let cas = support.appendingPathComponent("FeatherBundleSnapshots-v1")
		let id = UUID(), v = cas.appendingPathComponent(id.uuidString.lowercased())
		let obj = cas.appendingPathComponent("objects/00/"+String(repeating:"0",count:64))
		try write(obj,count: 200_000);try fm.setAttributes([.posixPermissions:0o400],ofItemAtPath:obj.path)
        try write(cas.appendingPathComponent("objects/00/unknown"),count:47)
        try write(cas.appendingPathComponent("objects/01/"+String(repeating:"1",count:64)),count:123) // writable => unverified
        try write(v.appendingPathComponent("catalog-v1/rows"),count:80)
        let checkpoint=cas.appendingPathComponent(".resume-v1")
        let cpReceipt=checkpoint.appendingPathComponent("receipt")
        try write(cpReceipt,count:232);try fm.setAttributes([.posixPermissions:0o400],ofItemAtPath:cpReceipt.path)
        try fm.linkItem(at:obj,to:checkpoint.appendingPathComponent(String(repeating:"0",count:64)))
        try write(v.appendingPathComponent("catalog-v1/not-index"),count:11)
		let refs = v.appendingPathComponent("refs")
		try fm.createDirectory(at: refs, withIntermediateDirectories: true)
		try fm.linkItem(at: obj,to: refs.appendingPathComponent("abc"))
		try write(v.appendingPathComponent("manifest"),count: 100)
		try write(v.appendingPathComponent("summary"),count: 72)
		try write(v.appendingPathComponent(".hidden/unknown"),count: 100_000)
		let old = docs.appendingPathComponent("Unsigned/old.app")
		try fm.createDirectory(at: old, withIntermediateDirectories: true)
		try fm.linkItem(at: obj,to: old.appendingPathComponent("linked-resource"))
		let outside = base.appendingPathComponent("external")
		try write(outside.appendingPathComponent("secret"),count: 500_000)
		try fm.createSymbolicLink(at: old.appendingPathComponent("external"), withDestinationURL: outside)
		let exported = docs.appendingPathComponent("Archives/large.ipa")
		try write(exported,count: 32)
		let sparseSize: UInt64 = (UInt64(30) << 30) + 17
		let fh = try FileHandle(forWritingTo: exported); try fh.truncate(atOffset: sparseSize); try fh.close()
		try write(support.appendingPathComponent("FeatherPrivate/Certificates/restricted-key"),count: 123)
		try write(support.appendingPathComponent("FeatherPrivate/pairingFile.plist"),count:65)
        try write(support.appendingPathComponent("FeatherPrivate/LegacyUntrusted/unknown"),count:27)
        let inbox = support.appendingPathComponent("FeatherDownloadInbox-v1")
		let slot = inbox.appendingPathComponent(UUID().uuidString), draft = inbox.appendingPathComponent(".incoming-" + UUID().uuidString)
		let spool = slot.appendingPathComponent("archive.ipa"), receipt = slot.appendingPathComponent("receipt.json")
		let marker = draft.appendingPathComponent("cancelled")
		try write(spool,count:10003); try write(receipt,count:47); try write(marker,count:0)
		try fm.linkItem(at:obj,to:draft.appendingPathComponent("already-in-canonical-pool"))
		try fm.createSymbolicLink(at:inbox.appendingPathComponent(UUID().uuidString),withDestinationURL:outside)
		try fm.createSymbolicLink(at:slot.appendingPathComponent("outside"),withDestinationURL:outside)
		try fm.setAttributes([.posixPermissions:0o000],ofItemAtPath:receipt.path)
		defer { try? fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:receipt.path) }
		let live = "FeatherSigning_" + UUID().uuidString, stale = "FeatherInstall_" + UUID().uuidString
		try write(tmp.appendingPathComponent(live+"/App/binary"),count: 16*1024)
		try write(tmp.appendingPathComponent(stale+"/Package.ipa"),count: 8*1024)
		try write(tmp.appendingPathComponent("unrelated/file"),count: 600_000)
		let lease1 = WorkspaceUseLease(live), lease2 = WorkspaceUseLease(live)
		lease1.release(); lease1.release()
		try check(WorkspaceUseLease.active.contains(live), "second owner remains after idempotent release")
		let report = try await StorageFootprintScan(documents: docs,support:support,temporary:tmp,leases:WorkspaceUseLease.active,
			staleBefore: Date().addingTimeInterval(3600)).measure()
		let inboxAllocation = try allocation(spool) + allocation(receipt) + allocation(marker)
		try check(report.inboxSlots==1 && report.inboxDrafts==1 && report[.downloadInbox].paths==4, "no path identities returned; symlink slot excluded")
		try check(report[.downloadInbox].logical == 210050 && report[.downloadInbox].allocated == inboxAllocation, "stat-only inbox: unreadable receipts included, canonical hardlinks not double counted")
		try check(fm.fileExists(atPath:marker.path) && fm.fileExists(atPath:spool.path), "inventory never expires, claims or revokes transfer-owned files")
		try check(report[.unknownLibrary].logical==181,"unrecognized catalog/object and writable representations classified separately")
		let objectAllocation = try allocation(obj)
		try check(report[.objects].allocated == objectAllocation && report[.objects].logical == 200_000, "CAS object allocated once")
		try check(report[.metadata].logical == 484 && report[.metadata].paths == 4, "hardlink refs and unexpected nested data excluded")
		try check(report[.oldImports].logical == 200_000 && report[.oldImports].allocated == 0,
		          "hardlinks preserve logical view, do not rebill blocks; no symlink traversal")
		try check(report[.exports].logical == sparseSize && report[.exports].allocated == (try allocation(exported)),
		          "30 GiB sparse export measured by stat, never read or mistaken for allocation")
		try check(report[.activeWork].logical == 16*1024 && report.leasedWorkspaces == 1 &&
		          report[.staleWork].logical == 8*1024 && report.observedStale == 1, "owned vs old staging; external / unknown not scanned")
		try check(report[.deviceMaterial].logical==65 && report[.privateOther].logical==27, "device and protected unidentified records separate from credentials")
        try check(report.workByPurpose[.signing]?.logical==16*1024 && report.workByPurpose[.archive]?.logical==8*1024, "alternate workspace purpose labels not additive to total")
        try check(report[.credentials].logical == 123 && !report.partial, "private data measured, no contents returned")
		lease2.release(); try check(WorkspaceUseLease.active.isEmpty, "lease eventually released")
		let prior = UUID(), missing = UUID()
		let versions = [prior:VersionSpaceMeasurement(logical:65536, insertedAtCommit:100),
		                id:VersionSpaceMeasurement(logical:65536, insertedAtCommit:12,storedAtCommit:7)]
		let totals = VersionSpaceTotals(versions,signedNewestFirst:[missing,id])
		try check(totals.logical == 131072 && totals.signedInsertions == 12 && totals.signedCoverage == 1 &&
		          totals.signedCount == 2 && totals.latestSigning == nil, "no inference for missing signed delta")
		let encoded = VersionSpaceTotals(versions,signedNewestFirst:[id])
		try check(encoded.latestSigning == 12 && encoded.latestStored == 7 && totals.latestStored == nil, "encoded sizes separate from raw and missing remains unknown")
		try check(VersionSpaceTotals(versions,signedNewestFirst:nil).signedInsertions == nil, "unavailable DB is not zero")
		try check(fm.fileExists(atPath: exported.path) && fm.fileExists(atPath: outside.appendingPathComponent("secret").path), "survey never mutates origins")
		print("PASS: storage inventory, no-follow, cross-category inode dedup, 30 GiB sparse archive, independent leases, precise/unknown signing delta")
	}
}
