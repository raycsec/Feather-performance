import Foundation

@main struct SwiftSmoke {
	static func main() async throws {
		let fm = FileManager.default
		let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
		let app = directory.appendingPathComponent("Smoke.app", isDirectory: true)
		let decoded = directory.appendingPathComponent("decoded", isDirectory: true)
		let archive = directory.appendingPathComponent("smoke.ipa")
		try fm.createDirectory(at: app, withIntermediateDirectories: true)
		try fm.createDirectory(at: decoded, withIntermediateDirectories: false)
		let info = Data("Synthetic Swift facade smoke".utf8)
		try info.write(to: app.appendingPathComponent("Info.plist"))
		try await FeatherArchiveIO.writeIPA(app: app, to: archive, compression: 1)
		try await FeatherArchiveIO.extractIPA(at: archive, to: decoded)
		let bytes = try Data(contentsOf: decoded.appendingPathComponent("Payload/Smoke.app/Info.plist"))
		guard bytes == info else { throw CocoaError(.fileReadCorruptFile) }
		let cancelled = directory.appendingPathComponent("cancel.swift.ipa")
		do {
			try await FeatherArchiveIO.writeIPA(app: app, to: cancelled, compression: 1, isCancelled: { true })
			throw CocoaError(.fileWriteUnknown)
		} catch is CancellationError {
			precondition(!fm.fileExists(atPath: cancelled.path))
		}
		try await ArchiveFailureFlow.run(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
		print("PASS: actual Swift async archive facade roundtrip and cancellation")
	}
}
