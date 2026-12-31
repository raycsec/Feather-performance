import SwiftUI
import CoreData
import Combine
import Nuke

private struct SpaceSlice: Identifiable {
	let title: LocalizedStringKey
	let bytes: UInt64
	let color: Color
	let id: Int
}

@MainActor struct StorageDashboardView: View {
	@State private var scan: StorageFootprint?
	@State private var cache: (PreviewUsage, PreviewUsage)?
	@State private var snapshotsLogical: UInt64?
	@State private var versionCount: Int?
	@State private var signedDelta: UInt64?
	@State private var latestDelta: UInt64?
	@State private var latestStored: UInt64?
	@State private var coverage: (Int, Int)?
	@State private var logBytes: UInt64?
	@State private var logFiles: Int?
	@State private var networkReported: Int?
	@State private var volumeAvailable: UInt64?
	@State private var volumeCapacity: UInt64?
	@State private var lastScan: Date?
	@State private var scanning = false
	private func size(_ v: UInt64) -> String { ByteCountFormatter.string(fromByteCount: Int64(clamping: v), countStyle: .file) }
	private func show(_ v: UInt64?) -> String { v.map(size) ?? NSLocalizedString("Not measured", comment: "") }

	private var slices: [SpaceSlice] {
		guard let scan else { return [] }
		let work = scan[.activeWork].allocated + scan[.recentWork].allocated + scan[.staleWork].allocated
		return [
			.init(title: "Shared objects", bytes: scan[.objects].allocated, color: .blue, id: 0),
			.init(title: "Library metadata", bytes: scan[.metadata].allocated, color: .cyan, id: 1),
			.init(title: "Legacy bundles", bytes: scan[.oldImports].allocated + scan[.oldSigned].allocated, color: .indigo, id: 2),
			.init(title: "Saved IPA archives", bytes: scan[.exports].allocated, color: .orange, id: 3),
			.init(title: "Workspaces", bytes: work, color: .yellow, id: 4),
			.init(title: "Artwork and preserved Files items", bytes: (cache?.0.allocated ?? 0) + (cache?.1.allocated ?? 0), color: .green, id: 5),
			.init(title: "Diagnostics", bytes: logBytes ?? 0, color: .purple, id: 6),
			.init(title: "Protected credential files", bytes: scan[.credentials].allocated, color: .gray, id: 7),
			.init(title: "Private download inbox", bytes: scan[.downloadInbox].allocated, color: .mint, id: 8),
            .init(title:"Device pairing data",bytes:scan[.deviceMaterial].allocated,color:.brown,id:9),
            .init(title:"Protected recovery and unidentified files",bytes:scan[.privateOther].allocated,color:.secondary,id:10),
            .init(title:"Unrecognized library storage",bytes:scan[.unknownLibrary].allocated,color:.pink,id:11)
		]
	}
	var body: some View {
		List {
			Section {
				if scanning { ProgressView("Measuring file allocations…") }
				if scan != nil {
					let sum = slices.reduce(UInt64(0)) { $0 + $1.bytes }
					LabeledContent("Measured file allocation", value: size(sum)).accessibilityIdentifier("storage.measuredAllocation")
					GeometryReader { geometry in
						HStack(spacing: 0) { ForEach(slices) { slice in
							slice.color.frame(width: CGFloat(Double(slice.bytes) / Double(max(1,sum))) * geometry.size.width)
						} }
					}
					.frame(height: 12).clipShape(Capsule()).accessibilityHidden(true)
					ForEach(slices) { slice in
						HStack { Circle().fill(slice.color).frame(width: 8, height: 8); Text(slice.title); Spacer()
							Text((slice.id == 6 && logBytes == nil || slice.id == 5 && cache == nil) ? NSLocalizedString("Not measured", comment: "") : size(slice.bytes)).foregroundStyle(.secondary).monospacedDigit() }
					}
					if scan?.partial == true { Text("Partial scan: unavailable or changing entries were not counted.").foregroundStyle(.secondary) }
				}
				LabeledContent("Volume available now", value: show(volumeAvailable))
				LabeledContent("Volume capacity", value: show(volumeCapacity))
				if let lastScan { LabeledContent("Last scan") { Text(lastScan, style: .time) } }
				Button("Rescan storage") { Task { await refresh() } }.disabled(scanning)
			} footer: {
				Text("These are allocated file blocks in the measured categories, not device-wide use or guaranteed free space. Shared object references and hard links are not counted twice. APFS clone allocations may overlap.")
			}
			Section("Library versions") {
				LabeledContent("Stored versions", value: versionCount.map { String($0) } ?? "—")
				LabeledContent("All versions, logical payload", value: show(snapshotsLogical))
				LabeledContent("Unique objects, stored representation", value: show(scan?[.objects].logical))
				LabeledContent("Object pool allocation", value: show(scan?[.objects].allocated))
				LabeledContent("Latest signing: new logical payload", value: show(latestDelta))
				LabeledContent("Latest signing: new stored representation", value: show(latestStored))
				LabeledContent("Signing additions with measurements", value: show(signedDelta))
				if let coverage { LabeledContent("Signed versions measured", value: "\(coverage.0) / \(coverage.1)") }
				Text("Signing additions count new uncompressed object bytes at commit, not physical bytes freed by deleting a signed version. Older versions without a receipt remain unmeasured.")
					.font(.footnote).foregroundStyle(.secondary)
			}
			Section("Workspaces and leases") {
				LabeledContent("Leased workspace allocation", value: show(scan?[.activeWork].allocated))
				LabeledContent("Observed leased directories", value: scan.map { String($0.leasedWorkspaces) } ?? "—")
				LabeledContent("Other current workspaces", value: show(scan?[.recentWork].allocated))
				LabeledContent("Past stale-work horizon", value: show(scan?[.staleWork].allocated))
				workRow("Temporary unpacked imports",.unpack)
                workRow("Signing materializations",.signing)
                workRow("Temporary install and export IPAs",.archive)
                workRow("Private transfer workspaces",.transfer)
                RunningJobsCount()
				Text("Temporary signing materializations and served install archives are owned by their jobs. An older directory is only a cleanup candidate; live leases are protected. This screen cannot remove them.")
					.font(.footnote).foregroundStyle(.secondary)
			}
			Section("Private download inbox") {
				detail("Completed transfer storage", .downloadInbox)
				LabeledContent("Handoff directories", value: scan.map { String($0.inboxSlots) } ?? "—")
				LabeledContent("Incoming draft directories", value: scan.map { String($0.inboxDrafts) } ?? "—")
				Text("The download service owns these private files. Active imports keep a lease; interrupted handoffs may still resume. Completion, cancellation and expiry are handled by the transfer owner. This screen only measures them.")
					.font(.footnote).foregroundStyle(.secondary)
			}
			Section("Storage details") {
				detail("Legacy imported bundles", .oldImports)
				detail("Legacy signed bundles", .oldSigned)
				NavigationLink("Review legacy library migration",destination:LegacyMigrationView())
				detail("Saved IPA archives", .exports)
                Text("Saved exports are your documents in Files → Feather → Archives. They are not automatically cleared.").font(.footnote).foregroundStyle(.secondary)
				detail("Private metadata and library projections", .metadata)
				detail("Protected credential files", .credentials)
                detail("Device pairing data",.deviceMaterial)
                detail("Protected recovery and unidentified files",.privateOther)
                detail("Unrecognized library storage",.unknownLibrary)
                NavigationLink("Manage diagnostic retention and logs",destination:DiagnosticsView())
				if let logFiles { LabeledContent("Committed log segments", value: String(logFiles)) }
				LabeledContent("Private log allocation", value: show(logBytes))
				if let networkReported { LabeledContent("Private network cache (reported size)", value: size(UInt64(max(0, networkReported)))) }
				Text("Private categories expose totals only. Keychain contents, external sources and the system’s own caches are not scanned. Durable library versions, exports, credentials and private indexes have no cleanup action here.")
					.font(.footnote).foregroundStyle(.secondary)
			}
			Section("Safe storage actions") {
                NavigationLink("Review cache and orphan cleanup",destination:StorageMaintenanceView())
            }
            Section("Rebuildable previews") {
				LabeledContent("Managed preview allocation", value: show(cache?.0.allocated))
				LabeledContent("Other Files allocation", value: show(cache?.1.allocated))
				NavigationLink(destination: CacheManagementView()) {
					Label("Review and clear selected previews", systemImage: "folder.badge.gearshape")
				}
			}
		}
		.navigationTitle("Storage management")
		.task { await refresh() }.refreshable { await refresh() }
	}

	private func workRow(_ label:LocalizedStringKey,_ type:WorkspacePurpose)->some View {
        LabeledContent(label,value:show(scan.map{$0.workByPurpose[type]?.allocated ?? 0}))
    }
    private func detail(_ title: LocalizedStringKey, _ region: StorageRegion) -> some View {
		VStack(alignment: .leading, spacing: 3) {
			Text(title)
			HStack {
				Text("Logical:"); Text(show(scan?[region].logical))
				Text("·"); Text("Allocated:"); Text(show(scan?[region].allocated))
			}.font(.caption).foregroundStyle(.secondary)
		}
	}

	// Only UUIDs, newest first; never fetch credentials, blob contents, or titles.
    private func signedIDs() async -> [UUID]? {
        let container = Storage.shared.container
        return await withCheckedContinuation { continuation in
            container.performBackgroundTask { context in
                let r = NSFetchRequest<NSDictionary>(entityName: "Signed")
                r.resultType = .dictionaryResultType; r.propertiesToFetch = ["uuid"]
                r.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
                r.fetchBatchSize = 128
                // The context and its values never cross queues. nil means
                // unavailable, distinct from an empty, successful measurement.
                let values = try? context.fetch(r).compactMap { ($0["uuid"] as? String).flatMap(UUID.init(uuidString:)) }
                continuation.resume(returning: values)
            }
        }
    }
	private func refresh() async {
		guard !scanning else { return }
		scanning = true; defer { scanning = false }
		let fm = FileManager.default
		let volume = await Task.detached(priority: .utility) { () -> (UInt64?, UInt64?) in
            let fs = try? FileManager.default.attributesOfFileSystem(forPath: FileManager.default.temporaryDirectory.path)
            return ((fs?[.systemFreeSize] as? NSNumber)?.uint64Value, (fs?[.systemSize] as? NSNumber)?.uint64Value)
        }.value
        guard !Task.isCancelled else { return }
        (volumeAvailable, volumeCapacity) = volume
		let measure = StorageFootprintScan(documents: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
			support: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
			temporary: fm.temporaryDirectory, leases: WorkspaceUseLease.active, staleBefore: JobCenter.shared.staleWorkspaceCutoff, sharedBefore:JobCenter.shared.abandonedSharedWorkspaceCutoff)
		guard let footprint = try? await measure.measure(), !Task.isCancelled else { return }
		scan = footprint
		if let u = try? await PublicPreviewCache.shared.usage() { cache = (u.1,u.2) } else { cache = nil }
		let summaries = try? await BundleSnapshots.shared.storageVersions()
		guard !Task.isCancelled else { return }
		versionCount = summaries?.count
		if let sums = summaries {
			let ids = await signedIDs()
            guard !Task.isCancelled else { return }
            let totals = await Task.detached(priority: .utility) {
                VersionSpaceTotals(sums.mapValues { VersionSpaceMeasurement(logical: $0.logicalBytes, insertedAtCommit: $0.newPayloadBytes, storedAtCommit: $0.newStoredBytes) }, signedNewestFirst: ids)
            }.value
			snapshotsLogical = totals.logical; signedDelta = totals.signedInsertions; latestDelta = totals.latestSigning; latestStored = totals.latestStored
			coverage = totals.signedCount.map { (totals.signedCoverage, $0) }
		} else { snapshotsLogical = nil; signedDelta = nil; latestDelta = nil; latestStored = nil; coverage = nil }
		let logs = await JobDiagnostics.shared.summary()
		logBytes = logs.available ? UInt64(max(0,logs.usedBytes)) : nil; logFiles = logs.available ? logs.files : nil
		networkReported = await PrivateImageCacheMeter.size()
		lastScan = Date()
	}
}

/// A byte tick in an unrelated operation does not change storage allocations.
/// Bind only this label to changes in the number of running jobs.
@MainActor private struct RunningJobsCount: View {
    @State private var runningCount = 0
    var body: some View {
        LabeledContent("Running jobs", value: String(runningCount))
            .onReceive(JobCenter.shared.$jobs.map { jobs in
                jobs.lazy.filter { $0.status == .running }.count
            }.removeDuplicates()) { runningCount = $0 }
    }
}
