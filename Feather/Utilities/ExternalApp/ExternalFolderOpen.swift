// A user-invoked Files "Open in" URL is only a request to review. The
// source still needs a scoped in-place open and the normal tree admission.
import Foundation

struct ExternalFolderOpen: Identifiable {
    let id = UUID()
    let url: URL
    init?(_ candidate: URL) {
        guard candidate.isFileURL,
              candidate.host?.isEmpty != false || candidate.host == "localhost",
              candidate.user == nil, candidate.password == nil,
              candidate.query == nil, candidate.fragment == nil,
              candidate.pathExtension.caseInsensitiveCompare("app") == .orderedSame else { return nil }
        url = candidate
    }
}
