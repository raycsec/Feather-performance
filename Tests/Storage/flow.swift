// Standalone test of the shipping Swift facade and C ABI. Documents are
// redirected to this test's isolated fixture, not a real user's library.
import Foundation

extension FileManager {
	private var fixtureDocuments: URL {
		URL(fileURLWithPath: ProcessInfo.processInfo.environment["EXTENT_FIXTURE_DOCS"]!, isDirectory: true)
	}
	var signed: URL { fixtureDocuments.appendingPathComponent("Signed") }
	var unsigned: URL { fixtureDocuments.appendingPathComponent("Unsigned") }
}

private final class Counter: @unchecked Sendable {
	private let lock = NSLock()
	private var events: [(Int64, Int64)] = []
	func update(_ done: Int64, _ total: Int64) { lock.lock(); events.append((done, total)); lock.unlock() }
	func check() {
		lock.lock(); defer { lock.unlock() }
		precondition(events.first?.0 == 0 && events.last?.0 == 1 && events.last?.1 == 1)
	}
}

@main struct StoreFlow {
	static func main() async throws {
		let fm = FileManager.default, data = Data(repeating: 42, count: 16384)
		let prior = fm.unsigned.appendingPathComponent(UUID().uuidString).appendingPathComponent("Own.app")
		try fm.createDirectory(at: prior, withIntermediateDirectories: true)
		try data.write(to: prior.appendingPathComponent("large"))
		for variant in 0..<3 {
			let isImport = variant != 2
			let job = fm.temporaryDirectory.appendingPathComponent((isImport ? "FeatherImport_" : "FeatherSigning_") + UUID().uuidString)
			defer { try? fm.removeItem(at: job) } // only this private test job
			let payload = isImport ? job.appendingPathComponent("Payload") : job
			let app = payload.appendingPathComponent("Own.app")
			try fm.createDirectory(at: app, withIntermediateDirectories: true)
			let resource = app.appendingPathComponent("large")
			try data.write(to: resource)
			func inode() throws -> UInt64 {
				(try fm.attributesOfItem(atPath: resource.path)[.systemFileNumber] as! NSNumber).uint64Value
			}
			let before = try inode(), counter = Counter()
			try await BundleExtentStore.compact(stagedTree: variant == 0 ? payload : app,
				matching: isImport ? nil : prior, progress: { counter.update($0, $1) })
			counter.check()
			let after = try inode(), contents = try Data(contentsOf: resource)
			precondition(after != before && contents == data)
		}
	}
}
