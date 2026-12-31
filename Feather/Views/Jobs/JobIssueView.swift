import SwiftUI

/// Keep the main message short. Only an explicit disclosure shows technical
/// identifiers. Neither screen readers nor the lock screen get arbitrary errors.
struct JobIssueView: View {
	let issue: JobIssue

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			Label(issue.reason.summary, systemImage: "exclamationmark.circle")
				.font(.subheadline.weight(.medium))
				.accessibilityIdentifier("job.issue." + issue.reason.rawValue)
			if let step = issue.reason.nextStep {
				Text(verbatim: step).font(.footnote)
			}
			DisclosureGroup(issueText("Details")) {
				VStack(alignment: .leading, spacing: 4) {
					if let phase = issue.phase {
						LabeledContent(issueText("Stage"), value: TaskWords.text(phase.rawValue))
					}
					LabeledContent(issueText("Reason code"), value: issue.reason.rawValue)
					if let location=issue.archiveRead {
                        LabeledContent(issueText("ZIP record"),value:location.part.title)
                        if let n=location.offset { LabeledContent(issueText("Archive byte offset"),value:n.formatted()) }
                        if let path=issue.archiveMember { LabeledContent(issueText("Relative path"),value:path) }
                    }
                    if let signer = issue.signer {
                        Text(verbatim: "\(ReviewedSignerFailure.errorDomain): \(signer.errorCode)")
                        if let member = signer.member { LabeledContent(issueText("Relative path"), value: member) }
                    }
					if let id = issue.id {
						Text(verbatim: issueText("Task ID") + ": " + id.uuidString)
							.accessibilityIdentifier("job.issue.uuid")
							.textSelection(.enabled)
					}
				}
				.font(.caption)
				.frame(maxWidth: .infinity, alignment: .leading)
			}
			.font(.footnote)
		}
	}
}
