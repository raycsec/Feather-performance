import SwiftUI

extension View {
	// SwiftUI sheets/full-screen covers have separate presentation roots. Apply
	// this to each app-owned surface, not only to the tab bar. Never overlay
	// system alerts, permission prompts, photo pickers or other apps' windows.
	func showingJobProgress() -> some View {
		safeAreaInset(edge: .top, spacing: 0) { JobBanner() }
	}
}

private struct JobBanner: View {
	@ObservedObject private var center = JobCenter.shared
	@State private var showJobs = false

	var body: some View {
		let active = center.jobs.filter { $0.status == .running }
		Group {
			if let primary = active.last {
				let state = primary.publicState(activeCount: active.count)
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
							Text(verbatim: state.percent ?? state.measurement ?? TaskWords.text("In progress"))
								.font(.caption).monospacedDigit().lineLimit(2)
							Image(systemName: "chevron.down")
								.font(.caption2).accessibilityHidden(true)
						}
						.font(.subheadline.weight(.medium))
						JobBar(state: state)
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

private struct JobBar: View {
	let state: PublicTaskState

	var body: some View {
		Group {
			if let fraction = state.fraction {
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
		let state = job.publicState(activeCount: 1)
		return VStack(alignment: .leading, spacing: 6) {
			Label(job.title.isEmpty ? state.operation.title : job.title, systemImage: state.operation.symbol)
				.font(.headline)
			HStack {
				Text(verbatim: state.phase == nil && job.status == .running ? job.stage : state.heading)
				Spacer()
				if job.status == .running {
					Text(verbatim: state.percent ?? TaskWords.text("In progress")).monospacedDigit()
				}
			}
			.foregroundStyle(.secondary)
			if job.status == .running {
				JobBar(state: state)
				if let measurement = state.measurement {
					Text(verbatim: measurement).font(.caption).foregroundStyle(.secondary)
				}
			}
			if let detail = job.detail, !detail.isEmpty {
				Text(verbatim: detail).font(.footnote)
			}
			if job.status == .interrupted && job.detail == nil {
				Text(verbatim: TaskWords.text("Return to the original screen to retry."))
					.font(.footnote)
			}
			if job.status == .running, center.canCancel(job.id) {
				Button(TaskWords.text("Cancel"), role: .destructive) { center.cancel(job.id) }
					.buttonStyle(.borderless)
			}
		}
		.padding(.vertical, 3)
	}
}
