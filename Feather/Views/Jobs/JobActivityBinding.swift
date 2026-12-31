// Presentation metadata only. Nothing here can launch, authenticate, cancel or resume work.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct JobActivityKey: Codable, Equatable {
    let id: UUID
    let started: Date
    let transferGeneration: Int?

    init(_ job: JobRecord) {
        id=job.id; started=job.startedAt
        transferGeneration=(job.kind == .download && job.awaitingSystemTransfer == true) ? (job.downloadRetryCount ?? 0) : nil
    }
    func matchesAttempt(_ job: JobRecord) -> Bool { id==job.id && started==job.startedAt }
}
struct JobActivityLink: Codable, Equatable {
    let activity: String // ActivityKit's opaque *presentation* ID, never sent to the public widget.
    let job: JobActivityKey
    var valid: Bool {
        (1...128).contains(activity.utf8.count) && activity.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0)
        } && job.started.timeIntervalSinceReferenceDate.isFinite && (job.transferGeneration.map { (0...3).contains($0) } ?? true)
    }
}

struct JobActivityBindings: Codable, Equatable {
    private(set) var version=1
    var current: JobActivityLink?
    private(set) var silent: Set<UUID>=[]
    private(set) var silentUntilIdle=false
    var valid:Bool {version==1 && silent.count<=16 && (current?.valid ?? true)}
    func permits(_ id:UUID)->Bool {!silentUntilIdle && !silent.contains(id)}
    mutating func avoidRestart(_ id:UUID){
        guard !silentUntilIdle else{return}
        if silent.count>=16 && !silent.contains(id){silent.removeAll();silentUntilIdle=true}
        else {silent.insert(id)}
    }
    mutating func prune(_ rows:[JobRecord]){
        // A daemon task can reattach later. Interrupted does NOT mean the user force-quit.
        let relevant=rows.filter{$0.status == .running || ($0.status == .interrupted && $0.awaitingSystemTransfer==true)}
        let ids=Set(relevant.map(\.id))
        silent.formIntersection(ids)
        if ids.isEmpty {silentUntilIdle=false}
    }
}

enum JobActivityRecovery {
    enum Decision: Equatable {case adopt, waitForInventory, endFinal, endSilently, suppressSameAttempt}
    static func decide(link:JobActivityLink, job:JobRecord?, live:Bool, publicState:PublicTaskState?, permitted:Bool, systemOwns:Bool,
                       matched:[UUID:Int]?, mayWait:Bool) -> Decision {
        guard let job, link.valid, link.job.matchesAttempt(job) else{return .endSilently}
        let pendingDaemon=job.kind == .download && job.awaitingSystemTransfer==true && job.hasStagedArchive != true
        if job.status != .running && !(job.status == .interrupted && pendingDaemon) { return live ? .endFinal : .endSilently }
        if systemOwns{return .endSilently}
        // Absent/dismissed/expired is ambiguous. Never recreate this old attempt based on the link.
        guard live,permitted else{return .suppressSameAttempt}
        // Additional cross-store consistency check only. Public display values
        // never provide the private UUID, permission or live-daemon proof.
        guard publicState?.operation == .download, publicState?.startedAt == link.job.started else{return .suppressSameAttempt}
        guard pendingDaemon,let generation=link.job.transferGeneration,
              generation == (job.downloadRetryCount ?? 0) else{return .suppressSameAttempt}
        guard let matched else{return mayWait ? .waitForInventory : .suppressSameAttempt}
        return job.status == .running && matched[job.id] == generation ? .adopt : .suppressSameAttempt
    }
}

/// Protected, replace-atomically single-link metadata. IO is isolated from the main actor.
/// A protected/newer/malformed sidecar is not an empty authorization and is never overwritten.
actor JobActivityBindingStore {
    enum Failure: Error {case invalid}
    let url:URL
    init(_ path:URL){url=path}
    func read()throws -> JobActivityBindings {
        let fd=open(url.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
        if fd<0 {if errno==ENOENT{return JobActivityBindings()};throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
        let f=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? f.close()}
        var st=stat()
        guard fstat(fd,&st)==0,(st.st_mode & mode_t(S_IFMT))==mode_t(S_IFREG),st.st_uid==geteuid(),st.st_nlink==1,
              st.st_size>0,st.st_size<=8192 else{throw Failure.invalid}
        guard let data=try f.read(upToCount:8193),data.count==Int(st.st_size) else{throw Failure.invalid}
        let v=try JSONDecoder().decode(JobActivityBindings.self,from:data)
        guard v.valid else{throw Failure.invalid}
        return v
    }
    func save(_ v:JobActivityBindings)throws {
        guard v.valid else{throw Failure.invalid}
        let parent=url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var st=stat()
        guard lstat(parent.path,&st)==0,(st.st_mode & mode_t(S_IFMT))==mode_t(S_IFDIR) else{throw Failure.invalid}
#if !os(Linux)
        var dir=parent,props=URLResourceValues();props.isExcludedFromBackup=true
        try dir.setResourceValues(props)
#endif
        let data=try JSONEncoder().encode(v);guard data.count<=8192 else{throw Failure.invalid}
#if os(iOS)
        try data.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
#else
        try data.write(to:url,options:.atomic)
#endif
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        // Never acknowledge a primary-owner transition before the exact slot
        // and its directory entry are durable. No writes for ordinary samples.
        for (p,flags) in [(url,O_RDWR),(parent,O_RDONLY|O_DIRECTORY)] {
            let fd=open(p.path,flags|O_CLOEXEC|O_NOFOLLOW)
            if fd<0 {throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
            let rc=fsync(fd),err=errno
            _=close(fd)
            if rc != 0 {throw POSIXError(POSIXErrorCode(rawValue:err) ?? .EIO)}
        }
    }
}
