// Copied ONLY into a disposable simulator checkout by run.py; never in the product target.
#if targetEnvironment(simulator)
import ActivityKit
import Foundation
import UIKit

@available(iOS 16.2, *)
@MainActor enum FeatherRuntimeActivityProbe {
    private enum ProbeError: Error { case unavailable, timeout, inconsistent }
    private typealias Live = Activity<FeatherTaskAttributes>
    private static var installed=false

    static func install() {
        guard ProcessInfo.processInfo.arguments.contains("--feather-runtime-activity-probe"), !installed else { return }
        installed=true
        Task {
            var checks:[String]=[]
            var result="failed", stage="foreground"
            var owned:[UUID]=[]
            let jobs=JobCenter.shared
            do {
                try await until { UIApplication.shared.applicationState == .active }
                guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw ProbeError.unavailable }
                stage="liveness-policy"
                guard JobActivityLiveness.isPresented(.active), JobActivityLiveness.isPresented(.stale),
                      !JobActivityLiveness.isPresented(.ended), !JobActivityLiveness.isPresented(.dismissed)
                else { throw ProbeError.inconsistent }
                checks.append("active-or-stale-only-liveness-policy")
                stage="request"
                guard Live.activities.isEmpty else { throw ProbeError.inconsistent } // new simulator only
                let first=jobs.start(.download,title:"fixture only",stage:"Downloading",systemTransfer:true)
                owned.append(first)
                jobs.progress(first,stage:"Downloading",current:25,total:200,unit:.bytes)
                try await until { Live.activities.contains { $0.content.state.phase == .downloading && $0.content.state.current == 25 && $0.content.state.total == 200 } }
                guard let live=Live.activities.first else {throw ProbeError.inconsistent}
                checks.append("observed-request-25-of-200")
                stage="concurrent"
                let second=jobs.start(.download,title:"other fixture",stage:"Downloading",systemTransfer:true)
                owned.append(second)
                jobs.progress(second,stage:"Downloading",current:64,total:nil,unit:.bytes)
                try await until { Live.activities.filter { $0.activityState == .active || $0.activityState == .stale }.count == 1 &&
                    Live.activities.contains(where: { $0.id == live.id && $0.content.state.activeCount == 2 && $0.content.state.current == 25 }) }
                checks.append("one-custom-activity-two-jobs")
                stage="phase"
                jobs.progress(first,stage:TaskPhase.waitingNetwork.rawValue)
                try await until { live.content.state.phase == .waitingNetwork && live.content.state.percent == nil }
                checks.append("phase-without-fabricated-fraction")
                stage="switch"
                jobs.cancel(first)
                try await until { live.content.state.activeCount == 1 && live.content.state.phase == .downloading &&
                    live.content.state.current == 64 && live.content.state.total == nil && live.content.state.percent == nil }
                checks.append("same-activity-switched-to-unknown-total")
                stage="end"
                // Observe Apple's final *content*, not just the local ledger, disappearance or a mock.
                jobs.interrupt(second,message:"synthetic",reason:.interrupted)
                try await until { (live.activityState == .ended || live.activityState == .dismissed) &&
                    live.content.state.phase == .interrupted && live.content.state.percent == nil && live.content.state.sampleETA == nil }
                checks.append("os-ended-with-interrupted-snapshot")
                result="passed"
            } catch ProbeError.unavailable { result="not-available" } catch {}
            for id in owned { jobs.cancel(id) }
            let destination=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("Activity-runtime-result.json")
            let data:[String:Any]=["mode":"instrumented-release-simulator","result":result,"lastStage":stage,"checks":checks,
                "visualLayoutObserved":false,"realBackgroundGrantObserved":false]
            do { try JSONSerialization.data(withJSONObject:data,options:[.sortedKeys]).write(to:destination,options:.atomic) }
            catch {} // Host timeout/failure, never a pass.
        }
    }
    private static func until(_ predicate: () -> Bool) async throws {
        let stop=ContinuousClock.now.advanced(by:.seconds(14))
        while !predicate() {
            if ContinuousClock.now >= stop { throw ProbeError.timeout }
            try await Task.sleep(nanoseconds:100_000_000)
        }
    }
}
#endif
