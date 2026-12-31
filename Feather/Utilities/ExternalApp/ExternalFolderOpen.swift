// A system document handoff is an offer, not a grant or proof of its contents.
import Foundation

enum SystemDocumentIntent: Equatable {
    case archive, appFolder

    /// Common to warm and cold launches. Never open a URL authority as a path,
    /// resolve a relative URL, inspect bytes or start a network request here.
    init?(_ candidate: URL) {
        guard candidate.baseURL == nil, candidate.isFileURL, candidate.absoluteString.utf8.count <= 32_768,
              let parts = URLComponents(url: candidate, resolvingAgainstBaseURL: false),
              parts.host?.isEmpty != false || parts.host?.lowercased() == "localhost",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, parts.percentEncodedPath.hasPrefix("/"),
              // Modern Foundation intentionally preserves percent-encoded NUL in
              // its decoded path view. Reject the actual encoded byte before
              // passing a URL to filesystem APIs; do not decode twice.
              !parts.percentEncodedPath.contains("%00"),
              !parts.path.hasPrefix("//"), !parts.percentEncodedPath.lowercased().contains("%2f"),
              !parts.path.contains("\\"), !parts.path.contains("\0"),
              !parts.path.split(separator: "/").contains("..") else { return nil }
        switch candidate.pathExtension.lowercased() {
        case "zip", "ipa", "tipa": self = .archive
        case "app": self = .appFolder
        default: return nil // The explicit in-app Files picker still accepts imprecise types.
        }
    }

    /// iOS may deliver an app-owned Documents/Inbox copy without a security
    /// scope. Only these local landing locations can substitute for a grant;
    /// never probe private Library/tmp paths merely because a URL names them.
    static func ownLandingFile(_ url: URL, documents: URL) -> URL? {
        guard SystemDocumentIntent(url) == .archive else { return nil }
        // Never follow the supplied provider path when no sandbox extension was granted.
        let roots = Set([documents.path, documents.resolvingSymlinksInPath().path])
        let parent = url.deletingLastPathComponent().path
        let leaf = url.lastPathComponent
        // The content probe and importer separately open a pinned, no-follow regular file.
        if roots.contains(parent) { return documents.appendingPathComponent(leaf) }
        if roots.contains(where: { parent == $0 + "/Inbox" }) {
            let inbox = documents.appendingPathComponent("Inbox", isDirectory: true)
            guard let values = try? inbox.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]),
                  values.isDirectory == true, values.isSymbolicLink == false else { return nil }
            return inbox.appendingPathComponent(leaf)
        }
        return nil
    }
}

struct ExternalFolderOpen: Identifiable {
    let id = UUID()
    let url: URL
    init?(_ candidate: URL) {
        guard SystemDocumentIntent(candidate) == .appFolder else { return nil }
        url = candidate
    }
}
