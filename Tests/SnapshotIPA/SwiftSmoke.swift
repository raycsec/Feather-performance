import Foundation

@main enum Smoke {
	static func main() async throws {
		let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
		let source = home.appendingPathComponent("Smoke.app"), store = home.appendingPathComponent("cas")
		let output = home.appendingPathComponent("test.ipa")
		try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
		try Data("test".utf8).write(to: source.appendingPathComponent("Info.plist"))
		let version = UUID()
		var stats = FSSnapshotStats()
		precondition(fs_snapshot(Int32(FS_CAPTURE), store.path, version.uuidString.lowercased(),
			source.path, nil, nil, nil, &stats) == 0)
		try FileManager.default.removeItem(at: source)
		try await SnapshotIPA.write(store: store, version: version, to: output, compression: 1,
			progress: { done,total in precondition(done >= 0 && done <= total) }, isCancelled: { false })
		let bytes = try Data(contentsOf: output)
		precondition(bytes.starts(with: [0x50,0x4b,0x03,0x04]))
		let cancelled = home.appendingPathComponent("cancel.ipa")
		do {
			try await SnapshotIPA.write(store: store, version: version, to: cancelled, compression: -2,
				progress: { _,_ in }, isCancelled: { true })
			preconditionFailure("ignored cancellation")
		} catch is CancellationError { precondition(!FileManager.default.fileExists(atPath: cancelled.path)) }
		print("PASS Swift -> native direct IPA and cancellation")
	}
}
