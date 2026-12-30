// Pinned, direct-child legacy version selection. Never dereference a Files-provided pathname after pinning.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum LegacyIssue: Error { case unavailable, unsafe, busy, changed, inconsistent }
final class LegacyVersionLease: @unchecked Sendable {
    private static let lock = NSLock()
    private static var taken = Set<UUID>()
    private let ids: Set<UUID>; private var released = false
    private init(_ ids: Set<UUID>) { self.ids = ids }
    static func acquire(_ ids: Set<UUID>) throws -> LegacyVersionLease {
        lock.lock(); defer { lock.unlock() }
        guard !ids.isEmpty, ids.isDisjoint(with: taken) else { throw LegacyIssue.busy }
        taken.formUnion(ids); return LegacyVersionLease(ids)
    }
    func release() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        if !released { released = true; Self.taken.subtract(ids) }
    }
    deinit { release() }
}

final class LegacyLibraryAnchor: @unchecked Sendable {
    static let flags = O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC
    let fd: Int32, name: String, url: URL
    private let hierarchy: [Int32], components: [String], appStatus: stat

    static func names(_ fd: Int32, visit: (String) throws -> Void) throws {
        let temp = openat(fd, ".", flags)
        guard temp >= 0 else { throw LegacyIssue.unavailable }
        guard let dir=fdopendir(temp) else { _=close(temp); throw LegacyIssue.unavailable }
        defer { closedir(dir) }
        while true {
            errno=0
            guard let e=readdir(dir) else { if errno != 0 { throw LegacyIssue.unavailable }; break }
            guard let n=withUnsafePointer(to:&e.pointee.d_name, {
                $0.withMemoryRebound(to:CChar.self,capacity:1) { String(validatingUTF8:$0) }
            }) else { throw LegacyIssue.unsafe }
            if n != "." && n != ".." { try visit(n) }
        }
    }
    /// Only fixed caller-selected anchors/components, not an external URL or a name from a receipt.
    init(anchor: URL, components parts: [String], strict: Bool, privateProjectionEvidence:Bool=false) throws {
        let root = open(anchor.path, Self.flags)
        guard root >= 0 else { throw LegacyIssue.unavailable }
        var opened=[root], path=anchor
        do {
            for n in parts {
                guard !n.isEmpty, n != ".", n != "..", !n.contains("/"), !n.utf8.contains(0),
                      let parent=opened.last else { throw LegacyIssue.unsafe }
                let f=openat(parent,n,Self.flags)
                guard f>=0 else { throw LegacyIssue.unavailable }
                opened.append(f);path.appendPathComponent(n,isDirectory:true)
            }
            let version=opened[opened.count-1]
            var match:(String,stat)?, entries=0,seenCandidate=false,seenEvidence=false
            try Self.names(version) { n in
                entries+=1; guard entries<=128 else { throw LegacyIssue.unsafe }
                var s=stat()
                guard fstatat(version,n,&s,AT_SYMLINK_NOFOLLOW)==0 else { throw LegacyIssue.changed }
                if n.lowercased().hasSuffix(".app") {
                    guard match==nil,n.utf8.count>4,s.st_mode & mode_t(S_IFMT)==mode_t(S_IFDIR) else { throw LegacyIssue.unsafe }
                    match=(n,s)
                } else if strict {
                    guard s.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),s.st_nlink==1,s.st_size==1 else {throw LegacyIssue.unsafe}
                    if n=="Feather-signature-candidate-v1" {guard !seenEvidence else{throw LegacyIssue.unsafe};seenCandidate=true}
                    else if privateProjectionEvidence && n=="Feather-signature-evidence-v1" && !seenCandidate {
                        var byte:UInt8=0;let h=openat(version,n,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
                        guard h>=0 else {throw LegacyIssue.unsafe};defer{_=close(h)}
                        guard read(h,&byte,1)==1,(2...4).contains(byte) else{throw LegacyIssue.unsafe};seenEvidence=true
                    } else {throw LegacyIssue.unsafe}
                }
            }
            guard let match else { throw LegacyIssue.unsafe }
            self.fd=version; name=match.0; appStatus=match.1; hierarchy=opened; components=parts
            url=path.appendingPathComponent(match.0,isDirectory:true)
        } catch { for f in opened.reversed(){_=close(f)}; throw error }
    }
    func readInfo() throws -> Data {
        let app=openat(fd,name,Self.flags);guard app>=0 else {throw LegacyIssue.changed};defer{_=close(app)}
        var a=stat();guard fstat(app,&a)==0,a.st_dev==appStatus.st_dev,a.st_ino==appStatus.st_ino else {throw LegacyIssue.changed}
        let info=openat(app,"Info.plist",O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard info>=0 else {throw LegacyIssue.unsafe};let h=FileHandle(fileDescriptor:info,closeOnDealloc:true)
        var s=stat()
        guard fstat(info,&s)==0,s.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),s.st_nlink==1,
              s.st_size>0,s.st_size<=4<<20,let data=try h.read(upToCount:Int(s.st_size)+1),data.count==Int(s.st_size) else {throw LegacyIssue.unsafe}
        return data
    }
    func verify() throws {
        for (i,n) in components.enumerated() {
            var current=stat(), held=stat()
            guard fstat(hierarchy[i+1],&held)==0,fstatat(hierarchy[i],n,&current,AT_SYMLINK_NOFOLLOW)==0,
                  held.st_dev==current.st_dev,held.st_ino==current.st_ino else { throw LegacyIssue.changed }
        }
        var s=stat()
        guard fstatat(fd,name,&s,AT_SYMLINK_NOFOLLOW)==0,s.st_dev==appStatus.st_dev,s.st_ino==appStatus.st_ino else {
            throw LegacyIssue.changed
        }
    }
    // Metadata-only preview. Never estimates reclaimability from st_blocks or follows a link.
    func estimate() throws -> (logical: UInt64, allocated: UInt64) {
        var size:UInt64=0, allocated:UInt64=0, count=0
        func walk(_ p:Int32,_ n:String,_ depth:Int) throws {
            count+=1; if count%128==0 {try Task.checkCancellation()}
            guard depth<96 else {throw LegacyIssue.unsafe}
            var s=stat()
            guard fstatat(p,n,&s,AT_SYMLINK_NOFOLLOW)==0 else {throw LegacyIssue.changed}
            switch s.st_mode & mode_t(S_IFMT) {
            case mode_t(S_IFDIR):
                let f=openat(p,n,Self.flags);guard f>=0 else {throw LegacyIssue.changed};defer{_=close(f)}
                try Self.names(f){try walk(f,$0,depth+1)}
            case mode_t(S_IFREG):
                guard s.st_nlink==1,s.st_size>=0,s.st_blocks>=0 else {throw LegacyIssue.unsafe}
                let (a,o)=size.addingReportingOverflow(UInt64(s.st_size))
                let (b,v)=allocated.addingReportingOverflow(UInt64(s.st_blocks)*512)
                guard !o && !v else {throw LegacyIssue.unsafe};size=a;allocated=b
            case mode_t(S_IFLNK): break // authority validates exact link target during capture, not during preview
            default: throw LegacyIssue.unsafe
            }
        }
        try walk(fd,name,0);try verify();return(size,allocated)
    }
    deinit { for f in hierarchy.reversed(){_=close(f)} }
}
