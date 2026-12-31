//
//  InstallProgressView.swift
//  Feather
//
//  Created by samara on 23.04.2025.
//

import SwiftUI
import IDeviceSwift

struct InstallProgressView: View {
	var app: AppInfoPresentable

	let jobID: UUID
	@ObservedObject private var center = JobCenter.shared

	init(app: AppInfoPresentable, viewModel _: InstallerStatusViewModel, jobID: UUID) {
		self.app = app
		self.jobID = jobID
	}

	var body: some View {
		HStack(alignment: .top, spacing: 12) {
			FRAppIconView(app: app)
				.frame(width: 40, height: 40)
				.accessibilityHidden(true)
			if let job = center.jobs.first(where: { $0.id == jobID }) {
				JobDisplayView(state:job.publicState(activeCount:1)) { state in
				VStack(alignment: .leading, spacing: 5) {
					HStack {
						Text(verbatim: state.heading)
						Spacer()
						if let percent = state.percent, job.status == .running {
							Text(verbatim: percent).monospacedDigit()
						}
					}
					.font(.subheadline.weight(.medium))
					if job.status == .running { JobBar(state: state) }
					if job.status != .interrupted { JobTimingView(job: job) }
					if let issue = job.visibleIssue { JobIssueView(issue: issue) }
					else if let detail = job.detail { Text(verbatim: detail).font(.caption) }
				}
                }
			} else {
				Text(verbatim: TaskWords.text("Preparing")).foregroundStyle(.secondary)
			}
		}
		.padding(.horizontal)
		.accessibilityElement(children: .contain)
	}
}
