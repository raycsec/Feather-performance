// Stream a library bundle directly into one ZIP64 output; never first duplicate the .app.
import Foundation

struct ArchiveHandler {
    let workspace: URL
    let appURL: URL
    init(appURL: URL) {
        self.appURL = appURL
        workspace = FileManager.default.temporaryDirectory.appendingPathComponent("FeatherInstall_" + UUID().uuidString, isDirectory: true)
    }
    func archive(progress: @escaping FeatherArchiveIO.ProgressUpdate, isCancelled: @escaping FeatherArchiveIO.CancellationCheck) async throws -> URL {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        let target = workspace.appendingPathComponent("Package.ipa")
        // Persisted picker order: No compression / Speed / Default / Best. Invalid legacy values use default.
        let levels = [0, 1, -1, 9], chosen = Self.getCompressionLevel()
        try await FeatherArchiveIO.writeIPA(app: appURL, to: target, compression: levels.indices.contains(chosen) ? levels[chosen] : -1,
                                            progress: progress, isCancelled: isCancelled)
        return target
    }
    func export(_ file: URL, name: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: fm.archives, withIntermediateDirectories: true)
        let cleanName = String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) ? String($0) : "_" }.joined().prefix(64))
        let destination = fm.archives.appendingPathComponent((cleanName.isEmpty ? "Feather" : cleanName) + "-" + UUID().uuidString + ".ipa")
        try fm.moveItem(at: file, to: destination)
        return destination
    }
    func clean() { try? FileManager.default.removeItem(at: workspace) }
    static func getCompressionLevel() -> Int { UserDefaults.standard.integer(forKey: "Feather.compressionLevel") }
}
