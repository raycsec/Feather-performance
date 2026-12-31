// Test-only, inserted into an isolated iOS simulator app. No private API or forced grants.
#if targetEnvironment(simulator)
import ActivityKit
import CryptoKit
import Foundation
import UIKit

@available(iOS 26.0, *)
@MainActor enum FeatherRuntimeGrantProbe {
    private typealias Live = Activity<FeatherTaskAttributes>
    private enum ProbeError: Error {case state,io}
    static func install() {
        guard ProcessInfo.processInfo.arguments.contains("--feather-runtime-grant-probe") else {return}
        Task {
            let docs=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
            let source=FileManager.default.temporaryDirectory.appendingPathComponent("grant-fixture-"+UUID().uuidString)
            defer {try? FileManager.default.removeItem(at:source)}
            let jobs=JobCenter.shared,stop=TransferCancellation()
            var id:UUID?,outcome="failed",mode="notStarted",bytes:Int64=0,matched=false,customDuplicate=false
            let block=64*1024,reps=96,total=Int64(block*reps)
            do {
                let timeout=ContinuousClock.now.advanced(by:.seconds(12))
                while UIApplication.shared.applicationState != .active {
                    if ContinuousClock.now >= timeout {throw ProbeError.state}
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                let digest=try await Task.detached(priority:.utility) {
                    guard FileManager.default.createFile(atPath:source.path,contents:nil) else {throw ProbeError.io}
                    let h=try FileHandle(forWritingTo:source);defer{try? h.close()}
                    var hash=SHA256()
                    for i in 0..<reps {let d=Data(repeating:UInt8(i),count:block);try h.write(contentsOf:d);hash.update(data:d)}
                    try h.synchronize();return Data(hash.finalize())
                }.value
                let k=jobs.start(.importApp,title:"",stage:TaskPhase.reading.rawValue,presentationPurpose:.folderInspection){stop.cancel()}
                id=k
                let read=try await Task.detached(priority:.utility) {
                    let h=try FileHandle(forReadingFrom:source);defer{try? h.close()}
                    var hash=SHA256(),n:Int64=0
                    while let d=try h.read(upToCount:block),!d.isEmpty {
                        try stop.check();hash.update(data:d);n+=Int64(d.count)
                        let current=n
                        await MainActor.run { jobs.progress(k,stage:TaskPhase.reading.rawValue,current:current,total:total,unit:.bytes) }
                        // Deliberately paced fixture reads, not invented bytes or a device benchmark.
                        try await Task.sleep(nanoseconds:90_000_000)
                    }
                    return (n,Data(hash.finalize()))
                }.value
                bytes=read.0;guard bytes==total && read.1==digest else {throw ProbeError.io}
                let deadline=ContinuousClock.now.advanced(by:.seconds(4))
                while ContinuousClock.now<deadline {
                    if let row=jobs.jobs.first(where:{$0.id==k}),let m=jobs.executionModes[k] {
                        switch m {
                        case .continued:
                            mode="delivered"
                            if let native=BackgroundTaskManager.shared.featherProbeProgress(k),
                               let current=row.current,let expected=row.total,
                               native.0==current,native.1==expected,current==total {
                                matched=true
                                customDuplicate=Live.activities.contains { ($0.activityState == .active || $0.activityState == .stale) &&
                                    $0.content.state.startedAt==row.startedAt && $0.content.state.operation == .inspectFolder }
                                if !customDuplicate {break}
                            }
                        case .requested:mode="requested-not-delivered"
                        case .finite:mode="finite-only"
                        case .foreground:mode="foreground-only"
                        case .scheduled:mode="wrong-scheduled-mode"
                        }
                    }
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                if mode=="delivered" {
                    guard matched && !customDuplicate else {throw ProbeError.state}
                    outcome="observed-delivered-grant-and-progress"
                } else if ["requested-not-delivered","finite-only","foreground-only"].contains(mode) {
                    outcome="not-granted-or-unavailable"
                }
                if let row=jobs.jobs.first(where:{$0.id==k}),row.status == .running {jobs.finish(k)}
            } catch {
                if let id { _=jobs.stopWithError(id,error) }
            }
            let result:[String:Any]=["result":outcome,"mode":mode,"verifiedReadBytes":bytes,
                "matchedPublishedCounters":matched,"customDuplicate":customDuplicate,
                "forcedSystemGrant":false,"physicalBackgroundOrSystemVisualsObserved":false]
            if let d=try? JSONSerialization.data(withJSONObject:result,options:.sortedKeys) {
                try? d.write(to:docs.appendingPathComponent("Activity-continued-result.json"),options:.atomic)
            }
        }
    }
}
#endif
