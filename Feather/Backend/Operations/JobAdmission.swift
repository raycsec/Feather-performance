import Foundation

enum JobResource: Equatable, Sendable { case io, sign, network, deviceInstall }
enum JobCapacityPolicy:String,Codable,Sendable { case standard,background,energy,thermal,memory,disk,unknown,smallDevice }
struct JobCapacityState:Equatable,Sendable {
    var activeIO=0,ioLimit=1,activeSign=0,activeNetwork=0,networkLimit=1,activeDevice=0,queued=0
    var policy:JobCapacityPolicy = .unknown
}
struct JobEnvironment:Sendable {
    let foreground:Bool,cores:Int,thermal:Bool,lowPower:Bool,memoryWarning:Bool
    let availableMemory:UInt64?,freeDisk:Int64?
    var diskProbePending=false
    var policy:JobCapacityPolicy {
        if thermal {return .thermal}
        if memoryWarning || availableMemory.map({$0 < 512 << 20}) == true {return .memory}
        if freeDisk.map({$0 < 768 << 20}) == true {return .disk}
        if lowPower {return .energy}
        if !foreground {return .background}
        if cores<3 {return .smallDevice}
        if availableMemory==nil || freeDisk==nil {return .unknown}
        return .standard
    }
    var ioLimit:Int { policy == .standard ? 2 : 1 }
    var networkLimit:Int { policy == .standard ? 2 : 1 }
}
enum JobInputSize {
    // Scheduling hint only, never a progress denominator or a disk reservation. No content read,
    // enumeration, copying, bookmark, provider download or change to a selected source.
    static func file(_ url:URL)->Int64? {
        guard url.isFileURL else{return nil}
        #if canImport(Darwin)
        let scoped=url.startAccessingSecurityScopedResource()
        defer {if scoped {url.stopAccessingSecurityScopedResource()}}
        #endif
        guard let v=try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
              v.isRegularFile==true,v.isSymbolicLink != true,let n=v.fileSize,n>=0 else {return nil}
        return Int64(n)
    }
}
struct JobAdmission {
    struct Request {
        let id:UUID,resource:JobResource,bytes:Int64?,scratch:Int64?,since:TimeInterval
        var bypasses=0
        var small:Bool {bytes.map{$0>=0 && $0<=16<<20} ?? false}
        var large:Bool {bytes.map{$0>=256<<20} ?? false}
        var local:Bool {resource == .io || resource == .sign}
    }
    struct Decisions {var grants:[UUID]=[],rejectSpace:[UUID]=[];var wakeAfter:TimeInterval?}
    static let maxPending=64,reserveSeconds:TimeInterval=1.5
    private(set) var active:[UUID:JobResource]=[:]
    private var held:[UUID:Request]=[:]
    private(set) var pending:[Request]=[]

    mutating func enqueue(_ id:UUID,resource:JobResource,inputBytes:Int64?=nil,minimumScratchBytes:Int64?=nil,now:TimeInterval=ProcessInfo.processInfo.systemUptime)->Bool {
        guard pending.count<Self.maxPending,!knows(id) else{return false}
        let small=inputBytes.map{$0>=0 && $0<=16<<20} ?? false
        // A flood of bulk/unknown inputs cannot occupy all waiting positions before a small
        // measured transfer or final device commit has a chance to enqueue.
        guard pending.count<Self.maxPending-4 || small || resource == .deviceInstall else{return false}
        pending.append(Request(id:id,resource:resource,bytes:inputBytes.flatMap{$0>=0 ? $0:nil},
            scratch:minimumScratchBytes.flatMap{$0>0 ? $0:nil},since:now));return true
    }
    func knows(_ id:UUID)->Bool {active[id] != nil || pending.contains(where:{$0.id==id})}
    mutating func withdraw(_ id:UUID){pending.removeAll{$0.id==id}}
    mutating func release(_ id:UUID){active.removeValue(forKey:id);held.removeValue(forKey:id)}
    func summary(_ e:JobEnvironment)->JobCapacityState {
        JobCapacityState(activeIO:held.values.filter(\.local).count,ioLimit:e.ioLimit,activeSign:active.values.filter{$0 == .sign}.count,
            activeNetwork:active.values.filter{$0 == .network}.count,networkLimit:e.networkLimit,
            activeDevice:active.values.filter{$0 == .deviceInstall}.count,queued:pending.count,policy:e.policy)
    }
    mutating func admit(_ e:JobEnvironment,now:TimeInterval)->Decisions {
        var d=Decisions()
        // Only a proven minimum can reject. Compressed input length is never used as required scratch.
        if let free=e.freeDisk {
            pending.removeAll { r in
                if r.local,let bytes=r.scratch,bytes>max(0,free) {d.rejectSpace.append(r.id);return true}
                return false
            }
        }
        while !pending.isEmpty {
            let s=summary(e)
            func eligible(_ r:Request)->Bool {
                if r.local,let minimum=r.scratch {
                    if e.diskProbePending && e.freeDisk==nil {return false}
                    if let free=e.freeDisk {
                        var left=max(0,free)
                        for h in held.values where h.local {left-=min(left,h.scratch ?? 0)}
                        if minimum>left {return false}
                    }
                }
                switch r.resource {
                case .deviceInstall: return s.activeDevice==0
                case .network: return s.activeNetwork<s.networkLimit
                case .sign: return s.activeSign==0 && s.activeIO<s.ioLimit
                case .io: return s.activeIO<s.ioLimit
                }
            }
            let entries=pending.indices.filter{eligible(pending[$0])}
            guard var i=entries.first else {break}
            // Local streams include signer staging; network/device control are independent.
            // Briefly reserve the spare slot for known-small work after a large stream starts.
            // With only bulk jobs, lend it back after the grace interval; never interrupt a live writer.
            let first=pending[i],age=max(0,now-first.since)
            let local=first.local
            let sharesLane:(Request)->Bool={local ? $0.local : ($0.resource == .network && first.resource == .network)}
            if first.large,held.values.contains(where:{sharesLane($0) && $0.large}),(local ? s.ioLimit:s.networkLimit)>1,
               age<12,first.bypasses<2 {
                if let short=entries.dropFirst().first(where:{sharesLane(pending[$0]) && pending[$0].small}) {
                    pending[i].bypasses+=1; i=short
                } else if age<Self.reserveSeconds {
                    d.wakeAfter=Self.reserveSeconds-age
                    guard let independent=entries.dropFirst().first(where:{!sharesLane(pending[$0])}) else {break}
                    i=independent
                }
            }
            let next=pending.remove(at:i);active[next.id]=next.resource;held[next.id]=next;d.grants.append(next.id)
        }
        return d
    }
    // Existing portable lifecycle suites use this fixed, injected snapshot, not host machine resources.
    mutating func admit(constrained:Bool)->[UUID] {
        admit(JobEnvironment(foreground:true,cores:6,thermal:false,lowPower:constrained,memoryWarning:false,
            availableMemory:1<<30,freeDisk:2<<30),now:ProcessInfo.processInfo.systemUptime).grants
    }
}
