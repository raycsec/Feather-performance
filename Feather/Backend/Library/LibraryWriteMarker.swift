// A capture UUID has one authority, even if two restored jobs arrive together.
// Disk errors are not evidence that a version is absent.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum LibraryWriteMarker {
    static func exists(_ item: URL) throws -> Bool {
        var status = stat()
        let rc = item.withUnsafeFileSystemRepresentation { p -> Int32 in
            guard let p else { return -1 }
            return lstat(p, &status)
        }
        if rc == 0 { return true }
        let err = errno
        if err == ENOENT { return false }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
    }

    static func reserve(_ marker: URL) throws {
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The bytes are just a version tag; ownership is the atomic no-clobber creation.
        try Data([1]).write(to: marker, options: .withoutOverwriting)
    }
}
