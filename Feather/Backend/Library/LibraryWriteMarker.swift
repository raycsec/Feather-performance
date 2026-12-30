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

    static func isVersionOne(_ item: URL) -> Bool {
        let fd = item.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var s = stat(), byte: UInt8 = 0
        return fstat(fd, &s) == 0 && (s.st_mode & S_IFMT) == S_IFREG && s.st_size == 1 &&
            s.st_nlink == 1 && read(fd, &byte, 1) == 1 && byte == 1
    }

    static func reserve(_ marker: URL) throws {
        try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        // The bytes are just a version tag; ownership is the atomic no-clobber creation.
        try Data([1]).write(to: marker, options: .withoutOverwriting)
    }
}
