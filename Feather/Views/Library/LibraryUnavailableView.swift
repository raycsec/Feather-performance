import SwiftUI

/// Do not mount @FetchRequest or show "empty" rows while the original store is unavailable.
@MainActor struct LibraryUnavailableView: View {
	@ObservedObject var access: LibraryAccess
	let deferredOpen: Bool

	private func words(_ key: String) -> String { NSLocalizedString(key,tableName:"StoreStartup",comment:"") }
	var body: some View {
		VStack(spacing: 14) {
			switch access.gate.phase {
			case let .unavailable(problem):
				Image(systemName:"externaldrive.badge.exclamationmark").font(.largeTitle).accessibilityHidden(true)
				Text(verbatim:words("Library unavailable")).font(.title2.bold())
				Text(verbatim:words(problem.kind == .locked ? "Unlock your device to open the library." :
					problem.kind == .full ? "Free up storage, then retry opening the same library." :
					problem.kind == .missing ? "The original database is missing. Feather will not create an empty replacement." :
					problem.kind == .identity ? "The database identity has changed. Feather will not treat it as your original library." :
					"The original library could not be opened. Feather has not reset it."))
				Text(verbatim:words("Library changes are paused.")).font(.footnote).foregroundStyle(.secondary)
				if let code = problem.code { Text(verbatim:"#\(code)").font(.caption.monospacedDigit()) }
				Button { access.request(.userRetry) } label: { Text(verbatim:words("Retry opening library")) }
					.buttonStyle(.borderedProminent).accessibilityIdentifier("library.open.retry")
			default: ProgressView { Text(verbatim:words("Opening library…")) }
			}
			if deferredOpen { Text(verbatim:words("After the library opens, select the original file or link again.")) }
		}
		.multilineTextAlignment(.center).padding()
        .safeAreaInset(edge:.top,spacing:0) { LibraryTransferStatus() }
	}
}

/// The independent system transfer may remain live while Core Data is waiting.
/// Use the same job/sample/expiry as ordinary screens, without mounting the
/// library's @FetchRequest views or starting any new operation.
@MainActor private struct LibraryTransferStatus: View {
    @ObservedObject private var center = JobCenter.shared
    var body: some View {
        let transfers=center.jobs.filter { $0.kind == .download && $0.status == .running }
        if let job=transfers.last {
            JobDisplayView(state:JobPaceStore.shared.publicSnapshot(for:job,activeCount:transfers.count)) { state in
                VStack(alignment:.leading,spacing:4) {
                    Label { Text(verbatim:state.heading) } icon: { Image(systemName:state.operation.symbol) }
                    JobBar(state:state)
                    let details=[state.percent,state.measurement,state.sampleSpeed,state.sampleETA].compactMap { $0 }
                    if !details.isEmpty { Text(verbatim:details.joined(separator:" · ")).font(.caption).monospacedDigit() }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal)
                .accessibilityElement(children:.combine)
            }
        }
    }
}
