// Foundation-only route policy, not a test of LaunchServices, Files, iOS scope or UI.
import Foundation

@main struct IntentProbe {
    static func main() throws {
        for spec in ["file:///inbox/Own.IPA", "file:///inbox/Own.tipa", "file://localhost/inbox/Own.ZIP",
                     "file:///inbox/Literal%2500%20archive.ipa", "file:///inbox/%E6%96%87%E4%BB%B6.tipa"] {
            precondition(SystemDocumentIntent(URL(string: spec)!) == .archive)
        }
        let app = URL(string: "file:///inbox/Build.app/")!
        precondition(SystemDocumentIntent(app) == .appFolder && ExternalFolderOpen(app)?.url == app)
        for (index, spec) in ["file:///inbox/Build", "file:///inbox/Build.appx", "file:///inbox/imprecise.blob",
                     "file:////server.invalid/Build.ipa", "file://server.invalid/Build.ipa", "file://localhost:42/Build.ipa",
                     "file://user@localhost/Build.ipa", "file://u:p@localhost/Build.app",
                     "file:///inbox/Build.zip?q", "file:///inbox/Build.zip#fragment",
                     "file:///inbox/invalid%2fBuild.ipa", "file:///inbox/%00name.ipa",
                     "file:///inbox/a/%2e%2e/name.ipa", "file:relative.ipa",
                     "feather://install/https://example.invalid/Build.ipa", "https://example.invalid/Build.ipa",
                     "file:///inbox/Nul%00inFolder/Build.app/"].enumerated() {
            // Never log a received URL. The ordinal identifies this fixed public test case.
            precondition(SystemDocumentIntent(URL(string: spec)!) == nil, "fixed negative document route #\(index + 1) was accepted")
        }
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let docs = root.appendingPathComponent("Documents"), inbox = docs.appendingPathComponent("Inbox")
        let lib = root.appendingPathComponent("Library"), other = docs.appendingPathComponent("Elsewhere")
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: lib, withIntermediateDirectories: false)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let escape = docs.appendingPathComponent("Linked")
        try fm.createSymbolicLink(at: escape, withDestinationURL: lib)
        for parent in [docs, inbox] {
            precondition(SystemDocumentIntent.ownLandingFile(parent.appendingPathComponent("Own.ipa"), documents: docs) != nil)
        }
        for parent in [lib, other, escape] {
            precondition(SystemDocumentIntent.ownLandingFile(parent.appendingPathComponent("Own.ipa"), documents: docs) == nil)
        }
        try fm.removeItem(at: inbox) // Only the temporary Inbox created above.
        try fm.createSymbolicLink(at: inbox, withDestinationURL: lib)
        precondition(SystemDocumentIntent.ownLandingFile(inbox.appendingPathComponent("Own.ipa"), documents: docs) == nil)
        print("PASS: Foundation local handoff admission, directory dispatch and unscoped landing paths")
    }
}
