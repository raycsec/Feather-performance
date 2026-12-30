// Stream a library bundle directly into one ZIP64 output; never first duplicate the .app.
import Foundation

struct ArchiveHandler {
    private let lease: WorkspaceUseLease
    let workspace: URL
    let id: UUID
    let legacy: URL
    init(id: UUID, legacy: URL) {
        self.id=id; self.legacy=legacy
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FeatherInstall_" + UUID().uuidString, isDirectory: true)
        workspace = directory; lease = WorkspaceUseLease(directory.lastPathComponent)
    }
    func archive(progress: @escaping FeatherArchiveIO.ProgressUpdate, isCancelled: @escaping FeatherArchiveIO.CancellationCheck) async throws -> URL {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        let target = workspace.appendingPathComponent("Package.ipa")
        // Persisted picker order: No compression / Speed / Default / Best. Invalid legacy values use default.
        let levels = [0, 1, -1, 9, -2], chosen = Self.getCompressionLevel()
        let level = levels.indices.contains(chosen) ? levels[chosen] : -2
        if LibraryPayload.publishedSnapshot(id) {
            // Verify and stream leased immutable spans directly to ZIP64; no full restored .app.
            try await SnapshotIPA.write(version:id,to:target,compression:level,progress:progress,isCancelled:isCancelled)
        } else {
            let appURL=try await LibraryPayload.stage(id:id,legacy:legacy,into:workspace,forSigning:false,cancelled:isCancelled,progress:progress)
            defer {try? FileManager.default.removeItem(at:appURL)}
            try await FeatherArchiveIO.writeIPA(app:appURL,to:target,compression:level,progress:progress,isCancelled:isCancelled)
        }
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
    func clean() { defer { lease.release() }; try? FileManager.default.removeItem(at: workspace) }
    static func getCompressionLevel() -> Int { (UserDefaults.standard.object(forKey: "Feather.compressionLevel") as? NSNumber)?.intValue ?? 4 }
}
