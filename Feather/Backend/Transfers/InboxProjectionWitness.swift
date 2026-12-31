import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A presentation-only "exists" check is insufficient to release the last received archive.
enum InboxProjectionWitness {
    private enum Failure {
        // Preserve a bounded, public OS category rather than relying on NSError's
        // reflection-based bridge of a private nested Swift error across tasks.
        static var unavailable: NSError { NSError(domain:NSPOSIXErrorDomain,code:Int(errno == 0 ? EIO : errno)) }
        static var inconsistent: NSError { NSError(domain:NSPOSIXErrorDomain,code:Int(ESTALE)) }
    }
    static func matches(_ root: URL, sealedInfo: Data) throws {
        guard !sealedInfo.isEmpty, sealedInfo.count <= 4 << 20 else { throw Failure.inconsistent }
        let dirFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let rootFD = open(root.path, dirFlags)
        guard rootFD >= 0 else { throw Failure.unavailable }
        defer { _ = close(rootFD) }
        let fd = dup(rootFD)
        guard fd >= 0 else { throw Failure.unavailable }
        guard let dir = fdopendir(fd) else { _ = close(fd); throw Failure.unavailable }
        defer { closedir(dir) }
        var entryCount=0, appName: String?
        while true {
            errno=0
            guard let ptr = readdir(dir) else { if errno != 0 { throw Failure.unavailable }; break }
            entryCount += 1
            guard entryCount <= 32 else { throw Failure.inconsistent }
            let name=withUnsafePointer(to:&ptr.pointee.d_name) { p in p.withMemoryRebound(to:CChar.self,capacity:1) { String(validatingUTF8:$0) } }
            guard let name else { throw Failure.inconsistent }
            if name.lowercased().hasSuffix(".app") {
                guard appName == nil else { throw Failure.inconsistent }; appName=name
            }
        }
        guard let appName else { throw Failure.inconsistent }
        let bundle=openat(rootFD,appName,dirFlags)
        guard bundle >= 0 else { throw Failure.unavailable }; defer { _ = close(bundle) }
        let info=openat(bundle,"Info.plist",O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        guard info >= 0 else { throw Failure.unavailable }; defer { _ = close(info) }
        var meta=stat()
        guard fstat(info,&meta)==0, meta.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),
              meta.st_nlink==1, meta.st_size==Int64(sealedInfo.count) else { throw Failure.inconsistent }
        let handle=FileHandle(fileDescriptor:info,closeOnDealloc:false)
        var at=0
        while at<sealedInfo.count {
            guard let part=try handle.read(upToCount:min(262144,sealedInfo.count-at)),!part.isEmpty,
                  part.elementsEqual(sealedInfo[at..<at+part.count]) else { throw Failure.inconsistent }
            at += part.count
        }
        var checked=stat()
        guard fstat(info,&checked)==0, meta.st_size==checked.st_size else { throw Failure.inconsistent }
        #if canImport(Darwin)
        let before=meta.st_ctimespec, after=checked.st_ctimespec
        #else
        let before=meta.st_ctim, after=checked.st_ctim
        #endif
        guard before.tv_sec==after.tv_sec,before.tv_nsec==after.tv_nsec else { throw Failure.inconsistent }
        // Verify pathname bindings after the read. If a projection is being
        // repaired concurrently, preserve the archive until they are stable.
        func same(_ fd:Int32, _ lookup:(UnsafeMutablePointer<stat>)->Int32) throws {
            var first=stat(),last=stat()
            guard fstat(fd,&first)==0, lookup(&last)==0, first.st_dev==last.st_dev, first.st_ino==last.st_ino,
                  first.st_mode==last.st_mode,first.st_size==last.st_size else { throw Failure.inconsistent }
        }
        try same(info) { fstatat(bundle,"Info.plist",$0,AT_SYMLINK_NOFOLLOW) }
        try same(bundle) { fstatat(rootFD,appName,$0,AT_SYMLINK_NOFOLLOW) }
        try same(rootFD) { lstat(root.path,$0) }
    }
}
