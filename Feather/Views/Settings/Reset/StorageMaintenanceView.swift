import SwiftUI
import Nuke

@MainActor struct StorageMaintenanceView: View {
    private enum Category:String,Identifiable {case images,http,work,orphans,checkpoint;var id:String{rawValue}}
    @ObservedObject private var jobs=JobCenter.shared
    @AppStorage(NetworkImageBudget.key) private var imageMiB=500
    @State private var images: Int?
    @State private var http: Int?
    @State private var httpLimit: Int?
    @State private var workEstimate: UInt64?
    @State private var previewWork:Task<Void,Never>?
    @State private var busy = false
    @State private var selection: Category?
    @State private var estimate: UInt64?
    @State private var candidateCount: UInt64?
    @State private var measuringPool=false
    @State private var checkpointToken: String?
    @State private var checkpointCoverage: UInt64?
    @State private var lastChange: Int64?
    @State private var lastVolume: Int64?
    @State private var notice: LocalizedStringKey?
    private var active:Bool {jobs.jobs.contains{$0.status == .running}}
    private var imageCache:DataCache? {ImagePipeline.shared.configuration.dataCache as? DataCache}
    private func size(_ n:Int64)->String {ByteCountFormatter.string(fromByteCount:n,countStyle:.file)}
    private func bytes(_ n:UInt64?)->String {n.map{size(Int64(clamping:$0))} ?? NSLocalizedString("Not measured",comment:"")}
    private func free()->Int64? {
        let d=FileManager.default
        return ((try? d.attributesOfFileSystem(forPath:d.temporaryDirectory.path))?[.systemFreeSize] as? NSNumber)?.int64Value
    }
    var body:some View {
        List {
            Section("Private image and network caches") {
                LabeledContent("Private image cache (provider-reported)",value:images.map{size(Int64($0))} ?? "—")
                Picker("Private image disk budget",selection:$imageMiB) {
                    ForEach(NetworkImageBudget.options,id:\.self){n in Text(verbatim:"\(n) MiB").tag(n)}
                }.disabled(imageCache==nil).onChange(of:imageMiB){n in imageCache?.sizeLimit=NetworkImageBudget.clamped(n)*1024*1024}
                Button("Review image cache cleanup"){prepare(.images)}.disabled(busy || active || images==nil)
                LabeledContent("Shared HTTP disk use (system-reported)",value:http.map{size(Int64($0))} ?? "—")
                LabeledContent("HTTP cache capacity",value:httpLimit.map{size(Int64($0))} ?? "—")
                Button("Review HTTP response cache cleanup"){prepare(.http)}.disabled(busy || active)
                Text("These provider-managed responses may contain private URLs. No entries are shown or copied to Files. Clearing either cache never removes cookies, credentials or user downloads.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Temporary workspaces") {
                LabeledContent("Past-horizon allocated estimate",value:bytes(workEstimate))
                Button("Review stale workspace cleanup"){prepare(.work)}.disabled(busy || active)
                Text("Only old, recognized private workspaces are candidates. Active leases, recent work and the private download inbox are excluded. Temporary shared IPAs expire after the last lease or a later cold-launch sweep.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Interrupted import checkpoint") {
                Button("Review retry checkpoint"){prepare(.checkpoint)}.disabled(busy || active)
                if let checkpointCoverage {
                    LabeledContent("Checkpoint logical coverage",value:bytes(checkpointCoverage))
                }
                Text("One private checkpoint can retain verified member data for retry with the same original. References are not another payload copy. During maintenance, a checkpoint older than 24 hours or under low disk space expires automatically. Discarding it never removes a library version and may free no disk blocks.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Unreferenced library objects") {
                Button("Verify orphan candidates"){prepare(.orphans)}.disabled(busy || active)
                Text("This explicitly checks private manifests and object ownership. Only verified objects without any version reference can be removed. A damaged library or unfinished transaction stops cleanup.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if busy {ProgressView("Measuring file allocations…");if previewWork != nil {Button("Cancel"){previewWork?.cancel()}}}
            if let notice {Text(notice).font(.footnote)}
            if lastChange != nil || lastVolume != nil {
                Section("Observed after cleanup") {
                    LabeledContent(measuringPool ? LocalizedStringKey("Observed object pool allocation decrease") : LocalizedStringKey("Category usage decrease"),value:lastChange.map(size) ?? "—")
                    LabeledContent("Observed volume free-space change",value:lastVolume.map(size) ?? "—")
                    Text("Providers may evict asynchronously. These samples can differ from the estimate and from actual device-wide savings.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Safe storage actions")
        .task {await refresh()}.refreshable {await refresh()}.onDisappear{previewWork?.cancel()}
        .confirmationDialog("Clear only this category?",isPresented:Binding(get:{selection != nil},set:{if !$0{selection=nil}}),presenting:selection) {category in
            Button("Confirm cleanup",role:.destructive){let reviewed=checkpointToken;Task{await clear(category,checkpoint:reviewed)}}
            Button("Cancel",role:.cancel){}
        }message:{category in
            if category == .checkpoint {
                Text("Discard only the reviewed checkpoint? It can speed up a retry with the same original file. Its logical coverage is not guaranteed reclaimable space.")
            } else {
                Text("Estimated usage eligible for cleanup:") + Text(" ") + Text(verbatim:bytes(estimate)) + Text(verbatim:candidateCount.map{" (\($0))"} ?? "")
            }
        }
    }
    private func survey()async throws -> StorageFootprint {
        let fm=FileManager.default
        return try await StorageFootprintScan(documents:fm.urls(for:.documentDirectory,in:.userDomainMask)[0],
            support:fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0],temporary:fm.temporaryDirectory,
            leases:WorkspaceUseLease.active,staleBefore:jobs.staleWorkspaceCutoff,sharedBefore:jobs.abandonedSharedWorkspaceCutoff).measure()
    }
    private func refresh()async {
        images=await PrivateImageCacheMeter.size();http=URLCache.shared.currentDiskUsage;httpLimit=URLCache.shared.diskCapacity
        let scan=try? await survey();workEstimate=scan?[.staleWork].allocated
    }
    private func prepare(_ category:Category) {
        guard !busy && !active else{return}
        busy=true
        previewWork=Task {
            defer{busy=false;previewWork=nil}
            notice=nil;lastChange=nil;lastVolume=nil;candidateCount=nil;checkpointToken=nil;measuringPool=false
            do {
                switch category {
                case .images:estimate=await PrivateImageCacheMeter.size().map{UInt64(max(0,$0))}
                case .http:estimate=UInt64(max(0,URLCache.shared.currentDiskUsage))
                case .work:let scan=try await survey();guard !scan[.recentWork].partial && !scan[.staleWork].partial else {throw LegacyIssue.unavailable};estimate=scan[.staleWork].allocated;candidateCount=UInt64(scan.observedStale)
                case .checkpoint:
                    guard let row=try await BundleSnapshots.shared.memberCheckpoint() else {
                        checkpointCoverage=nil;notice="No retry checkpoint is available.";return
                    }
                    checkpointToken=row.token;checkpointCoverage=row.pinnedBytes;estimate=nil;candidateCount=1
                case .orphans:let preview=try await BundleSnapshots.shared.garbagePreview();estimate=preview.allocatedBytes;candidateCount=preview.count
                }
                if estimate==0 && (candidateCount ?? 0)==0 {notice="Nothing in this category was eligible at the time of the check.";return}
                try Task.checkCancellation();selection=category
            } catch is CancellationError {notice=nil} catch {notice="Cleanup was not authorized. Storage may be busy, unavailable or damaged."}
        }
    }
    private func clear(_ category:Category,checkpoint reviewed:String?)async {
        guard !busy && !active else{return}
        busy=true;defer{busy=false};let volumeBefore=free()
        do {
            var before:UInt64?,after:UInt64?
            switch category {
            case .images:
                guard let provider=imageCache else{throw LegacyIssue.unavailable}
                before=await PrivateImageCacheMeter.size().map{UInt64(max(0,$0))};provider.removeAll()
                // An asynchronous provider is not observed as zero until it says so.
                try? await Task.sleep(nanoseconds:300_000_000);after=await PrivateImageCacheMeter.size().map{UInt64(max(0,$0))}
            case .http:
                before=UInt64(max(0,URLCache.shared.currentDiskUsage));ResponseCacheCleanup.clear(.shared)
                after=UInt64(max(0,URLCache.shared.currentDiskUsage))
            case .work:
                before=try await survey()[.staleWork].allocated
                guard !active else{throw LegacyIssue.busy}
                let cutoff=jobs.staleWorkspaceCutoff, shared=jobs.abandonedSharedWorkspaceCutoff, tmp=FileManager.default.temporaryDirectory
                _=await Task.detached(priority:.utility){JobWorkspaceCleaner.sweep(root:tmp,before:cutoff,protectedNames:WorkspaceUseLease.active,sharedBefore:shared)}.value
                after=try await survey()[.staleWork].allocated
            case .checkpoint:
                guard let key=reviewed else{throw LegacyIssue.changed}
                before=try await survey()[.objects].allocated;measuringPool=true
                guard !active else{throw LegacyIssue.busy}
                try await BundleSnapshots.shared.discardMemberCheckpoint(expected:key)
                after=try await survey()[.objects].allocated;checkpointToken=nil;checkpointCoverage=nil
            case .orphans:
                measuringPool=true;before=try await survey()[.objects].allocated
                guard !active else{throw LegacyIssue.busy}
                try await BundleSnapshots.shared.collectGarbage() // system-exclusive lease, reverify; never manual unlink
                after=try await survey()[.objects].allocated
            }
            if let before,let after{lastChange=Int64(clamping:before)-Int64(clamping:after)}
            if let prior=volumeBefore,let now=free(){lastVolume=now-prior}
            notice="Cleanup finished. Only measured changes are shown."
        }catch {notice="Cleanup was not authorized. Storage may be busy, unavailable or damaged."}
        await refresh()
    }
}
