import SwiftUI

extension View {
	// SwiftUI sheets/full-screen covers have separate presentation roots. Apply
	// this to each app-owned surface, not only to the tab bar. Never overlay
	// system alerts, permission prompts, photo pickers or other apps' windows.
	func showingJobProgress() -> some View {
		safeAreaInset(edge: .top, spacing: 0) { JobBanner() }
	}
}

/// One scheduled appearance change at the real sample expiry, not periodic
/// re-publication from the task or an attempt to keep an app alive.
struct JobDisplayView<Content:View>:View {
    @Environment(\.scenePhase) private var scene
    let state:PublicTaskState
    @ViewBuilder let content:(PublicTaskState)->Content
    var body:some View {
        if scene == .active,let from=state.lastObservation,let expiry=state.staleDeadline,expiry>Date() {
            TimelineView(.explicit([from,expiry])) { context in content(state.displaySnapshot(at:max(context.date,Date()))) }
        } else { content(state.displaySnapshot(at:Date())) }
    }
}
private struct JobBanner: View {
	@ObservedObject private var center = JobCenter.shared
	@State private var showJobs = false

	var body: some View {
		let active = center.jobs.filter { $0.status == .running }
		VStack(spacing: 0) {
			if let primary = active.last {
				JobDisplayView(state:primary.publicState(activeCount:active.count)) { state in
				Button {
					showJobs = true
				} label: {
					VStack(alignment: .leading, spacing: 3) {
						HStack(spacing: 8) {
							Image(systemName: state.operation.symbol)
								.accessibilityHidden(true)
							Text(verbatim: state.heading).lineLimit(2)
							if active.count > 1 {
								Text(verbatim: "+\(active.count - 1)")
									.foregroundStyle(.secondary)
									.accessibilityLabel(state.additionalCountLabel ?? "")
							}
							Spacer(minLength: 0)
							Text(verbatim: state.percent ?? (state.phase == .awaitingUpdate ? state.heading:TaskWords.text("In progress")))
								.font(.caption).monospacedDigit().lineLimit(2)
							Image(systemName: "chevron.down")
								.font(.caption2).accessibilityHidden(true)
						}
						.font(.subheadline.weight(.medium))
						JobBar(state: state)
						JobTimingView(job: primary, compact: true)
					}
					.padding(.horizontal)
					.padding(.vertical, 5)
					.frame(minHeight: 44)
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.background(.regularMaterial)
				.accessibilityElement(children: .combine)
				.accessibilityHint(TaskWords.text("Shows all tasks"))
                }
			}
		}
		.sheet(isPresented: $showJobs) {
			NavigationStack {
				JobHistoryView()
					.toolbar {
						ToolbarItem(placement: .confirmationAction) {
							Button(TaskWords.text("Done")) { showJobs = false }
						}
					}
			}
		}
	}
}

struct JobBar: View {
	let state: PublicTaskState

	var body: some View {
		Group {
            if state.phase == .awaitingUpdate {
                // No animated progress suggesting another byte was observed.
                Image(systemName:"clock").foregroundStyle(.secondary)
            } else if let fraction = state.fraction {
                ProgressView(value: fraction)
            } else {
				ProgressView()
			}
		}
		.progressViewStyle(.linear)
		.accessibilityHidden(true) // Adjacent labels already report the precise value.
	}
}

struct JobHistoryView: View {
	@ObservedObject private var center = JobCenter.shared

	var body: some View {
		List {
			SigningRouteHistorySection()
			JobCapacityView()
			let active = center.jobs.filter { $0.status == .running }
			let recent = center.jobs.filter { $0.status != .running }
			if !active.isEmpty {
				Section(TaskWords.text("Active")) {
					ForEach(active) { row($0) }
				}
			}
			if !recent.isEmpty {
				Section(TaskWords.text("Recent")) {
					ForEach(recent) { row($0) }
				}
			}
			if center.persistenceUnavailable {
				Text(verbatim: TaskWords.text("Task history could not be saved or loaded."))
					.foregroundStyle(.secondary)
			} else if center.jobs.isEmpty {
				Text(verbatim: TaskWords.text("No tasks yet")).foregroundStyle(.secondary)
			}
		}
		.navigationTitle(TaskWords.text("Tasks"))
	}

	private func row(_ job: JobRecord) -> some View {
		return JobDisplayView(state:job.publicState(activeCount:1)) { state in
        VStack(alignment: .leading, spacing: 6) {
			Label(job.title.isEmpty ? state.operation.title : job.title, systemImage: state.operation.symbol)
				.font(.headline)
			HStack {
				Text(verbatim: state.phase == nil && job.status == .running ? job.stage : state.heading)
				Spacer()
				if job.status == .running {
					Text(verbatim: state.percent ?? (state.phase == .awaitingUpdate ? state.heading:TaskWords.text("In progress"))).monospacedDigit()
				}
			}
			.foregroundStyle(.secondary)
			if job.status == .running {
				JobBar(state: state)
				Text(verbatim: executionDetail(job)).font(.footnote).foregroundStyle(.secondary)
			}
			if let n=job.receivedPackageBytes { LabeledContent(issueText("Received package bytes"),value:n.formatted()).font(.caption).monospacedDigit() }
            if let facts=job.archiveReuse { ArchiveReuseDetails(facts:facts) }
			if let attempts=job.downloadRetryCount {
				LabeledContent(issueText("Download retries used"),value:"\(attempts) / 3")
				if [JobStatus.running,.interrupted].contains(job.status) {
					LabeledContent(issueText("Automatic retries remaining"),value:String(max(0,3-attempts)))
				}
				if job.status == .running,let due=job.downloadRetryAt {
					LabeledContent(issueText("Earliest next transfer")) {Text(due,style:.time)}
					let start=Date()
					if due>start { Text(timerInterval:start...due,countsDown:true,showsHours:true).monospacedDigit() }
					Text(verbatim:issueText("The system may wait longer for connectivity.")).font(.footnote)
				}
			}
			if job.status != .interrupted {
				JobTimingView(job: job)
			}
			if let issue = job.visibleIssue {
				JobIssueView(issue: issue)
			} else if let detail = job.detail, !detail.isEmpty {
				Text(verbatim: detail).font(.footnote)
			}
			if job.requiresInboxConsent {
				Button(issueText("Resume received import")) { DownloadManager.shared.resumeReceivedImport(job.id) }
					.buttonStyle(.borderless)
			}
			if center.canCancel(job.id) {
				Button(TaskWords.text("Cancel"), role: .destructive) { center.cancel(job.id) }
					.buttonStyle(.borderless)
			}
		}
		.padding(.vertical, 3)
        }
	}

	/// Describe *observed* ownership only; a progress bar or a Live Activity isn't runtime.
	private func executionDetail(_ job: JobRecord) -> String {
		if job.isParkedImport { return issueText("Received. Waiting for system processing time or for Feather to open.") }
		if job.kind == .download && job.awaitingSystemTransfer == true {
			return issueText("The system manages the network transfer, not the import.")
		}
		switch center.executionModes[job.id] ?? .foreground {
		case .requested: return issueText("Continued processing requested; not yet granted.")
		case .continued: return issueText("Continued processing granted. The system can stop this work.")
		case .scheduled: return issueText("Using scheduled system time to import the received file.")
		case .finite: return issueText("Only limited background time is available.")
		case .foreground: return issueText("App processing. No background time is confirmed.")
		}
	}
}
