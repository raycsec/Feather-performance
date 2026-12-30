// Read ordinary Info.plist metadata off the UI actor. A projected .app contains
// no executable: do not ask Bundle to find or load code to populate a library row.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct LibraryAppMetadata: Sendable {
    let identifier: String
    let displayName: String
    let version: String?
    let icon: String?

    static func read(_ app: URL) throws -> Self {
        let invalid = NSError(domain: "Feather.ArchiveIO", code: 14)
        let directory = app.withUnsafeFileSystemRepresentation { p -> Int32 in
            guard let p else { return -1 }; return open(p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directory >= 0 else { throw invalid }; defer { close(directory) }
        let fd = openat(directory, "Info.plist", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_size > 0, s.st_size <= 4*1024*1024,
              let bytes = try file.read(upToCount: Int(s.st_size) + 1), bytes.count == s.st_size,
              let plist = (try? PropertyListSerialization.propertyList(from: bytes, options: [], format: nil)) as? [String: Any]
        else { throw invalid }
        func field(_ value: Any?, limit: Int) -> String? {
            guard let string = value as? String, !string.isEmpty, string.utf8.count <= limit,
                  string.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return string
        }
        guard let identifier = field(plist["CFBundleIdentifier"], limit: 255) else { throw invalid }
        let name = field(plist["CFBundleDisplayName"], limit: 512) ?? field(plist["CFBundleName"], limit: 512) ?? identifier
        let version = field(plist["CFBundleShortVersionString"], limit: 128) ?? field(plist["CFBundleVersion"], limit: 128)
        var icon: String?
        for family in ["CFBundleIcons", "CFBundleIcons~ipad"] where icon == nil {
            let icons = plist[family] as? [String: Any], main = icons?["CFBundlePrimaryIcon"] as? [String: Any]
            icon = field((main?["CFBundleIconFiles"] as? [String])?.last, limit: 255)
        }
        icon = icon ?? field((plist["CFBundleIconFiles"] as? [String])?.last, limit: 255) ?? field(plist["CFBundleIconFile"], limit: 255)
        if let x = icon, x == "." || x == ".." || x.contains("/") || x.contains("\\") || x.contains(":") { icon = nil }
        return Self(identifier: identifier, displayName: name, version: version, icon: icon)
    }
}
