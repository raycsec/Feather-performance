// Test-only, fresh Simulator. Actual URLSession daemon + ActivityKit + production JobCenter.
#if targetEnvironment(simulator)
import ActivityKit
import Foundation
import UIKit
import Darwin

@available(iOS 16.2, *)
@MainActor enum FeatherRuntimeRelaunchProbe {
    private typealias Live=Activity<FeatherTaskAttributes>
    private struct Receipt:Codable {let job:UUID;let card:String;let minimum:Int64}
    private enum Issue:Error {case refused,timeout,invalid}
    private static var started=false

    static func install() {
        let args=ProcessInfo.processInfo.arguments
        let start=args.firstIndex(of:"--feather-runtime-reconnect-first")
        guard !started, start != nil || args.contains("--feather-runtime-reconnect-second") else{return}
        started=true
        Task {
            let fm=FileManager.default
            let support=fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            let doc=fm.urls(for:.documentDirectory,in:.userDomainMask)[0]
            let receipt=support.appendingPathComponent("FeatherRuntimeSyntheticReceipt.json")
            let signal=doc.appendingPathComponent(start == nil ? "Activity-reconnected.json" : "Activity-reconnect-started.json")
            let sidecar=JobActivityBindingStore(support.appendingPathComponent("FeatherActivityPresentation/link-v1.json"))
            var result="failed", stage="front", cleanup:UUID?, readyToExit=false
            do {
                try await until {UIApplication.shared.applicationState == .active}
                guard ActivityAuthorizationInfo().areActivitiesEnabled else{throw Issue.refused}
                if let i=start {
                    stage="fixture"
                    guard args.indices.contains(i+1),let url=URL(string:args[i+1]),url.scheme=="http",url.host=="127.0.0.1",
                          url.user==nil,url.password==nil,url.port != nil,url.path=="/fixture.ipa",url.query==nil,url.fragment==nil else{throw Issue.invalid}
                    let d=DownloadManager.shared.startDownload(from:url);cleanup=d.jobID
                    stage="firstLiveBytes"
                    try await until {Live.activities.contains{ $0.content.state.phase == .downloading && ($0.content.state.current ?? 0)>0 } }
                    guard let live=Live.activities.first(where:{$0.content.state.phase == .downloading}),
                          let minimum=live.content.state.current, minimum>0 else{throw Issue.invalid}
                    stage="privateBinding"
                    try await until {
                        guard let b=try? await sidecar.read() else{return false}
                        return b.current?.activity==live.id && b.current?.job.id==d.jobID && b.current?.job.transferGeneration==0
                    }
                    try JSONEncoder().encode(Receipt(job:d.jobID,card:live.id,minimum:minimum)).write(to:receipt,options:.atomic)
                    result="download-and-first-binding-observed";readyToExit=true
                } else {
                    stage="previousSyntheticReceipt"
                    let saved=try JSONDecoder().decode(Receipt.self,from:Data(contentsOf:receipt));cleanup=saved.job
                    stage="realSystemInventory"
                    try await until {DownloadManager.shared.activityTransferInventory != nil}
                    guard DownloadManager.shared.activityTransferInventory?[saved.job]==0 else {throw Issue.refused}
                    guard let old=Live.activities.first(where:{$0.id==saved.card && ($0.activityState == .active || $0.activityState == .stale)}) else{throw Issue.refused}
                    stage="sameCardFreshBytes"
                    try await until {
                        guard let row=JobCenter.shared.jobs.first(where:{$0.id==saved.job}), row.status == .running,
                              row.awaitingSystemTransfer==true, (row.current ?? 0)>saved.minimum,
                              let binding=try? await sidecar.read() else{return false}
                        return binding.current?.job.id==saved.job && binding.current?.activity==old.id &&
                            old.content.state.phase == .downloading && (old.content.state.current ?? 0)>saved.minimum &&
                            Live.activities.filter{$0.activityState == .active || $0.activityState == .stale}.count==1
                    }
                    stage="finalCleanup"
                    JobCenter.shared.cancel(saved.job)
                    try await until { (old.activityState == .ended || old.activityState == .dismissed) && old.content.state.phase == .cancelled }
                    result="passed";try? fm.removeItem(at:receipt)
                }
            } catch Issue.refused {result="not-available"}catch{}
            if !readyToExit,let cleanup {JobCenter.shared.cancel(cleanup)}
            let report:[String:Any]=["result":result,"stage":stage,"containsIdentifiers":false,
                "physicalDevice":false,"systemVisualsInspected":false]
            do {
                try JSONSerialization.data(withJSONObject:report, options:[.sortedKeys]).write(to:signal,options:.atomic)
                // The first invocation intentionally simulates abrupt process loss, NOT user
                // force-quitting. Do not gracefully close/cancel the real OS transfer here.
                if readyToExit {_exit(73)}
            } catch {}
        }
    }

    private static func until(_ predicate: () async->Bool) async throws {
        let stop=ContinuousClock.now.advanced(by:.seconds(18))
        while !(await predicate()) {
            if ContinuousClock.now>=stop {throw Issue.timeout}
            try await Task.sleep(nanoseconds:100_000_000)
        }
    }
}
#endif
