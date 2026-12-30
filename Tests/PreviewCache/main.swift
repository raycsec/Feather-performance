import Foundation

private struct TestError: Error {}
private let fm = FileManager.default
private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLbtAAAAABJRU5ErkJggg==")!
private func check(_ predicate: Bool, _ message: String) throws {
	if !predicate { print("FAIL:", message); throw TestError() }
}
private func files(_ path: URL) throws -> [URL] {
	try fm.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)
}
private final class Gate: @unchecked Sendable {
	let entered = DispatchSemaphore(value: 0), leave = DispatchSemaphore(value: 0)
}
@main enum Main {
	static func main() async throws {
		let root = URL(fileURLWithPath: CommandLine.arguments[1])
		let docs = root.appendingPathComponent("Documents"), support = root.appendingPathComponent("Application Support")
		try fm.createDirectory(at: docs, withIntermediateDirectories: true)
		let store = PublicPreviewCache(documents: docs, support: support)
		let shared = try await store.folderURL(), pool = shared.appendingPathComponent("Previews")

		let a = await store.image(category: .library, key: "first secret path") { png }
		let b = await store.image(category: .bundled, key: "built in artwork") { png }
		let hit = await store.image(category: .library, key: "first secret path") { fatalError("unnecessary rerender") }
		try check(a == png && b == png && hit == png, "round trip")
		let (categories, total, other) = try await store.usage()
		try check(other.files == 0, "separate unmanaged accounting")
		try check(total.files == 1 && total.logical == png.count && total.allocated > 0, "real allocation and physical single slot")
		try check(categories[.library]?.files == 1 && categories[.bundled]?.files == 1, "cross-category sharing")
		let jointEstimate = try await store.estimatedReclaim(.library)
		let joint = try await store.clear(.library)
		try check(jointEstimate == 0 && joint.measuredUnlinkedAllocation == 0, "shared bytes never claimed as reclaimed")
		try check(try files(pool).count == 1, "other category kept")

		let old = try files(pool)[0]
		let foreign = Data("not a preview; belongs to user".utf8)
		try foreign.write(to: old)
		let replaced = await store.image(category: .bundled, key: "built in artwork") { png }
		try check(replaced == png && (try? Data(contentsOf: old)) == foreign, "untrusted replace is ignored and preserved")
		let valid = try files(pool).first { $0 != old }!
		try fm.removeItem(at: valid)
		let rebuilt = await store.image(category: .bundled, key: "built in artwork") { png }
		try check(rebuilt == png && (try? files(pool).count) == 2, "deleted preview regenerates")
		let unknown = pool.appendingPathComponent("notes.txt")
		try foreign.write(to: unknown)
		let soloEstimate = try await store.estimatedReclaim(.bundled)
		let solo = try await store.clear(.bundled)
		try check(soloEstimate > 0 && solo.measuredUnlinkedAllocation == soloEstimate, "measured verified unlinks")
		let repeated = try await store.clear(.bundled)
		try check(repeated.measuredUnlinkedAllocation == 0, "idempotent cleanup reports no phantom free space")
		let empty = try await store.usage()
		try check(empty.1.files == 0 && empty.2.files == 2, "actual foreign files remain separately measured")
		try check((try? Data(contentsOf: unknown)) == foreign && (try? Data(contentsOf: old)) == foreign, "unknown + edited preserved")

		let gate = Gate()
		let job = Task { await store.image(category: .library, key: "active") {
			gate.entered.signal(); gate.leave.wait(); return png
		} }
		_ = await Task.detached { gate.entered.wait(timeout: .now() + 5) == .success }.value
		do { try await store.clear(.library); throw TestError() } catch PublicPreviewCache.Failure.busy {}
		gate.leave.signal()
		try check(await job.value == png, "leased render succeeded")
		let secret = support.appendingPathComponent("never-expose")
		try foreign.write(to: secret)
		let indexedBlob = try files(pool).first { $0 != unknown && $0 != old }!
		try fm.removeItem(at: indexedBlob)
		try fm.createSymbolicLink(at: indexedBlob, withDestinationURL: secret)
		try await store.clear(.library)
		try check((try? Data(contentsOf: secret)) == foreign, "symlink target untouched")
		try check((try? fm.destinationOfSymbolicLink(atPath: indexedBlob.path)) != nil, "foreign symlink preserved")

		// Files replaced the entire pool. A symlink must never become a write target.
		let parked = shared.appendingPathComponent("Moved by owner")
		try fm.moveItem(at: pool, to: parked)
		try fm.createSymbolicLink(at: pool, withDestinationURL: support)
		let fallback = await store.image(category: .library, key: "offline") { png }
		try check(fallback == png && (try files(support).filter { $0.pathExtension == "png" }).isEmpty, "no publication through symlink")
		try fm.removeItem(at: pool)
		try fm.moveItem(at: parked, to: pool)

		// A real authorized bundle-relative PNG is accepted, even if another
		// file has the same name elsewhere; a linked file/path traversal is not.
		let app = docs.appendingPathComponent("Signed").appendingPathComponent(UUID().uuidString).appendingPathComponent("Mine.app")
		try fm.createDirectory(at: app, withIntermediateDirectories: true)
		try png.write(to: app.appendingPathComponent("Icon@2x.png"))
		try fm.createSymbolicLink(at: app.appendingPathComponent("Leak.png"), withDestinationURL: secret)
		try check(PublicPreviewCache.libraryPNG(app: app, iconName: "Icon", documents: docs) == png, "bounded real source")
		try check(PublicPreviewCache.libraryPNG(app: app, iconName: "Leak", documents: docs) == nil, "linked source ignored")
		try check(PublicPreviewCache.libraryPNG(app: app, iconName: "../Icon", documents: docs) == nil, "invalid basename ignored")

		let projection = support.appendingPathComponent("FeatherLibraryViews-v1/views/" + UUID().uuidString + "/Visible.app")
		try fm.createDirectory(at: projection, withIntermediateDirectories: true)
		try png.write(to: projection.appendingPathComponent("Shown.png"))
		try check(PublicPreviewCache.libraryPNG(app: projection, iconName: "Shown", documents: docs, support: support) == png, "authorized private UI projection")
		let forbidden = support.appendingPathComponent("FeatherLibraryViews-v1/private/" + UUID().uuidString + "/NotAView.app")
		try fm.createDirectory(at: forbidden, withIntermediateDirectories: true)
		try png.write(to: forbidden.appendingPathComponent("Shown.png"))
		try check(PublicPreviewCache.libraryPNG(app: forbidden, iconName: "Shown", documents: docs, support: support) == nil, "no arbitrary private source")
		try fm.createSymbolicLink(at: projection.appendingPathComponent("Other.png"), withDestinationURL: forbidden.appendingPathComponent("Shown.png"))
		try check(PublicPreviewCache.libraryPNG(app: projection, iconName: "Other", documents: docs, support: support) == nil, "no private projection escapes")

		let bytes = Data("test cleanup transaction".utf8)
		let testName = UUID().uuidString + ".png"
		let index = support.appendingPathComponent("FeatherPreviewCatalog-v1")
		let next = ["version": 1, "refs": [:], "pending": [testName: PublicPreviewCache.digest(bytes)]] as [String: Any]
		try JSONSerialization.data(withJSONObject: next).write(to: index.appendingPathComponent("catalog.json"))
		let quarantine = index.appendingPathComponent("Quarantine")
		try fm.createDirectory(at: quarantine, withIntermediateDirectories: true)
		// Simulate termination after capture but before verifying/deleting.
		try bytes.write(to: quarantine.appendingPathComponent(testName))
		let restarted = PublicPreviewCache(documents: docs, support: support)
		try await restarted.reclaim(); try await restarted.reclaim()
		try check(!fm.fileExists(atPath: quarantine.appendingPathComponent(testName).path), "crash recovery idempotent")
		// If another object was captured and a new occupant claimed its old
		// slot meanwhile, BOTH must survive (no overwrite/no recursive delete).
		try JSONSerialization.data(withJSONObject: next).write(to: index.appendingPathComponent("catalog.json"))
		try foreign.write(to: quarantine.appendingPathComponent(testName))
		try bytes.write(to: pool.appendingPathComponent(testName))
		try await PublicPreviewCache(documents: docs, support: support).reclaim()
		let recovered = try files(shared.appendingPathComponent("Recovered Items"))
		try check(recovered.contains { (try? Data(contentsOf: $0)) == foreign } &&
		          (try? Data(contentsOf: pool.appendingPathComponent(testName))) == bytes, "conflict retained")
		print("PASS: private refs, dedup, measured allocation, leases, replacement, deletion, symlinks, two crash windows and idempotent reclamation")
	}
}
