//
//  DownloadButtonView.swift
//  Feather
//
//  Created by samsam on 7/25/25.
//

import SwiftUI
import AltSourceKit
import NimbleViews

struct DownloadButtonView: View {
	let sourceURL: URL?
	let source: ASRepository?
	let app: ASRepository.App
	@ObservedObject private var downloadManager = DownloadManager.shared

	var body: some View {
		ZStack {
			if let currentDownload = downloadManager.getDownload(by: app.currentUniqueId) {
				SourceTransferButton(download: currentDownload)
					.compatTransition()
			} else {
				Button {
					if let url = app.currentDownloadUrl {
						_ = downloadManager.startDownload(
							from: url,
							id: app.currentUniqueId,
							sourceProvenance: _sourceProvenance()
						)
					}
				} label: {
					Text(.localized("Get"))
						.lineLimit(0)
						.font(.headline.bold())
						.foregroundStyle(Color.accentColor)
						.padding(.horizontal, 24)
						.padding(.vertical, 6)
						.background(Color(uiColor: .quaternarySystemFill))
						.clipShape(Capsule())
				}
				.buttonStyle(.borderless)
				.compatTransition()
			}
		}
		.animation(.easeInOut(duration: 0.3), value: downloadManager.getDownload(by: app.currentUniqueId) != nil)
	}

	private func _sourceProvenance() -> SourceAppProvenance? {
		guard let source else { return nil }
		return SourceAppProvenance(sourceURL: sourceURL, repository: source, app: app)
	}
}

// Only active download rows subscribe to progress; idle catalog cells do not
// rebuild for every byte/entry. Cancellation follows real capability, not 75%.
private struct SourceTransferButton: View {
	let download: Download
	@ObservedObject private var center = JobCenter.shared

	var body: some View {
		let job = center.jobs.first(where: { $0.id == download.jobID })
        if let job {
            JobDisplayView(state:job.publicState(activeCount:1)) { state in
                transferButton(state:state,canCancel:job.status == .running && center.canCancel(download.jobID))
            }
        } else { transferButton(state:nil,canCancel:false) }
    }
    private func transferButton(state:PublicTaskState?,canCancel:Bool)->some View {
		Button {
			guard canCancel else { return }
			DownloadManager.shared.cancelDownload(download)
		} label: {
			HStack(spacing: 5) {
				if let percent = state?.percent {
					Text(verbatim: percent).font(.caption).monospacedDigit()
                } else if state?.phase == .awaitingUpdate {
                    Image(systemName:"clock")
				} else {
					ProgressView().controlSize(.small)
				}
				Image(systemName: canCancel ? "stop.circle" : "archivebox")
			}
			.frame(minHeight: 44)
		}
		.buttonStyle(.borderless)
		.disabled(!canCancel)
		.accessibilityLabel(canCancel ? TaskWords.text("Cancel download") : (state?.heading ?? TaskWords.text("Preparing")))
		.accessibilityValue(state?.phase == .awaitingUpdate ? TaskWords.text("Awaiting update") : (state?.percent ?? TaskWords.text("In progress")))
	}
}
