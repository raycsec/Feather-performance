// Check the fresh private materialization before handing arbitrary bundle metadata
// to a path-based signer. Valid internal symlinks may still be exported, but the
// signer does not get a tree containing aliases, cycles, hardlinks or special files.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum LegacySigningAdmission {
    /// Well-separated from a failed digest of the immutable library bytes.
    struct InvalidBundleInfo: Error {}

    static func check(_ app: URL, cancelled: @escaping @Sendable ()->Bool) async throws {
        let work=Task.detached(priority:.utility) {
            func visit(_ dir:Int32,_ depth:Int) throws {
                guard depth<=96 else {throw LegacyIssue.unsafe}
                if Task.isCancelled || cancelled(){throw CancellationError()}
                try LegacyLibraryAnchor.names(dir) { file in
                    var s=stat();guard fstatat(dir,file,&s,AT_SYMLINK_NOFOLLOW)==0 else {throw LegacyIssue.changed}
                    switch s.st_mode & mode_t(S_IFMT) {
                    case mode_t(S_IFDIR):
                        let fd=openat(dir,file,LegacyLibraryAnchor.flags);guard fd>=0 else {throw LegacyIssue.changed}
                        defer{_=close(fd)};try visit(fd,depth+1)
                    case mode_t(S_IFREG):
                        guard s.st_nlink==1 else {throw LegacyIssue.unsafe}
                        if file=="Info.plist" {
                            guard s.st_size>0,s.st_size<=4<<20 else {throw InvalidBundleInfo()}
                            let fd=openat(dir,file,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
                            guard fd>=0 else {throw LegacyIssue.changed}
                            let h=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
                            guard let data=try h.read(upToCount:Int(s.st_size)+1),data.count==Int(s.st_size) else {throw LegacyIssue.changed}
                            guard let values=(try? PropertyListSerialization.propertyList(from:data,options:[],format:nil)) as? [String:Any]
                            else {throw InvalidBundleInfo()}
                            if depth==0 || values["CFBundleExecutable"] != nil {
                                guard let n=values["CFBundleExecutable"] as? String,!n.isEmpty,n != ".",n != "..",
                                      !n.contains("/"),!n.contains("\\"),!n.utf8.contains(0),n.utf8.count<=255 else {throw LegacyIssue.unsafe}
                                var exe=stat()
                                guard fstatat(dir,n,&exe,AT_SYMLINK_NOFOLLOW)==0,exe.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),exe.st_nlink==1 else {throw LegacyIssue.unsafe}
                            }
                        }
                    default: throw LegacyIssue.unsafe
                    }
                }
            }
            var info=stat();let root=open(app.path,LegacyLibraryAnchor.flags)
            guard root>=0 else {throw LegacyIssue.unsafe};defer{_=close(root)}
            guard fstatat(root,"Info.plist",&info,AT_SYMLINK_NOFOLLOW)==0,info.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG) else {throw LegacyIssue.unsafe}
            try visit(root,0)
        }
        try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{work.cancel()})
    }
}
