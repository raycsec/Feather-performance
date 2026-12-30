import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Independent transaction namespace. Only its owner may resume it. The migration
// never unlinks an old Files root, even when byte equality or an inode number matches.
enum LegacyAdoption {
    private static func flush(marker:URL)throws {
        let fd=open(marker.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);guard fd>=0 else{throw LegacyIssue.unavailable}
        defer{_=close(fd)};guard fsync(fd)==0 else{throw LegacyIssue.unavailable}
    }
    private static func flushTree(_ fd:Int32,depth:Int=0)throws {
        guard depth<=1 else{throw LegacyIssue.unsafe}
        try LegacyLibraryAnchor.names(fd){n in
            let f=openat(fd,n,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);guard f>=0 else{throw LegacyIssue.unsafe}
            defer{_=close(f)};var s=stat();guard fstat(f,&s)==0 else{throw LegacyIssue.changed}
            if s.st_mode & mode_t(S_IFMT)==mode_t(S_IFDIR) {try flushTree(f,depth:depth+1)}
            else {guard s.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),s.st_nlink==1,fsync(f)==0 else{throw LegacyIssue.unavailable}}
        }
        guard fsync(fd)==0 else{throw LegacyIssue.unavailable}
    }
    @MainActor static func perform(id:UUID,signed:Bool,identifier:String,documents:URL,views:URL,store:URL,policy:Int,
                        checkRow:()throws->Void,versionExists:()throws->Bool,
                        readInfo:()async throws->Data,publish:(LegacySnapshotIO.Result)async throws->Void,
                        progress:@escaping LegacySnapshotIO.Progress) async throws {
        let ownership=try LegacyVersionLease.acquire([id]);defer{ownership.release()}
        try checkRow()
        let fm=FileManager.default
        func path(_ group:String)->URL {views.appendingPathComponent(group).appendingPathComponent(id.uuidString)}
        let marker=path("migration"),projection=path("views")
        let record=Data(([1,signed ? 1:0] as [UInt8])+Array(id.uuidString.utf8))
        guard !(try LibraryWriteMarker.exists(path("pending"))),!(try LibraryWriteMarker.exists(path("deleting"))) else {throw LegacyIssue.busy}
        if try LibraryWriteMarker.exists(marker) {
            guard (try fm.attributesOfItem(atPath:marker.path)[.size] as? NSNumber)?.intValue==record.count,
                  try Data(contentsOf:marker)==record else {throw LegacyIssue.inconsistent}
        } else {
            if try versionExists() {
                guard try LibraryWriteMarker.exists(projection) else {throw LegacyIssue.inconsistent}; return
            }
            guard !(try LibraryWriteMarker.exists(projection)) else {throw LegacyIssue.inconsistent}
            try fm.createDirectory(at:marker.deletingLastPathComponent(),withIntermediateDirectories:true)
            try record.write(to:marker,options:.withoutOverwriting)
            try flush(marker:marker);try flush(marker:marker.deletingLastPathComponent());try flush(marker:views)
        }
        let result:LegacySnapshotIO.Result
        if try versionExists() {
            result=try await LegacySnapshotIO.operate(store:store,id:id,progress:progress)
        } else {
            let old=try LegacyLibraryAnchor(anchor:documents,components:[signed ? "Signed":"Unsigned",id.uuidString],strict:true)
            let first=try await LegacySnapshotIO.operate(store:store,id:id,source:old,policy:policy,progress:progress)
            result=try await LegacySnapshotIO.operate(store:store,id:id,progress:progress)
            guard first.seal==result.seal else {throw LegacyIssue.inconsistent}
            try old.verify()
        }
        let info=try await readInfo()
        try await LegacySnapshotIO.utility {
            guard info.count<=4<<20,let dict=try PropertyListSerialization.propertyList(from:info,options:[],format:nil) as? [String:Any],
                  dict["CFBundleIdentifier"] as? String==identifier else {throw LegacyIssue.inconsistent}
        }
        try checkRow();try Task.checkCancellation()
        if !(try LibraryWriteMarker.exists(projection)) {try await publish(result)}
        try await LegacySnapshotIO.utility {
            let display=try LegacyLibraryAnchor(anchor:views,components:["views",id.uuidString],strict:true,privateProjectionEvidence:true)
            guard display.name==result.name,try display.readInfo()==info else {throw LegacyIssue.inconsistent}
            // Flush only the bounded, reconstructed private projection.
            try flushTree(display.fd);try flush(marker:projection.deletingLastPathComponent())
        }
        try checkRow();try Task.checkCancellation()
        try fm.removeItem(at:marker)
        try flush(marker:marker.deletingLastPathComponent())
    }
}
