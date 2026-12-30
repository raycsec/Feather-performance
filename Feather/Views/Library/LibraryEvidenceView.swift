import SwiftUI

extension LibrarySignatureEvidence {
	/// Confirmation belongs to an installation *attempt*, and is not a property of a library version.
	var heading: String {
		switch self {
		case .candidate: return issueText("Signature candidate · not verified by iOS")
		case .missingProfile: return issueText("No embedded provisioning profile")
		case .notCandidate: return issueText("No developer-signature candidate detected")
		case .incompleteMetadata: return issueText("Incomplete signing metadata")
		case .unknown: return issueText("Signing status unknown")
		}
	}
	var explanation: String {
		switch self {
		case .candidate: return issueText("The package contains signature structures, a profile and signing resources. Only iOS can decide whether this installation is allowed.")
		case .missingProfile: return issueText("No embedded provisioning profile was found in this version. This alone does not prove the executable is unsigned. Sign with your own matching profile or export.")
		case .notCandidate: return issueText("Inspection did not identify a developer signature. This result does not distinguish an unsigned executable from an ad hoc signature. Sign with your own identity or export.")
		case .incompleteMetadata: return issueText("Signing resources or the embedded profile are incomplete. Reimport a complete package, sign it with your own identity, or export.")
		case .unknown: return issueText("There is no conclusive inspection record for this version. Reimport the original to inspect it, sign with your own identity, or export.")
		}
	}
}

extension ImportInspection {
	static func displayEvidence(_ uuid: String?, candidate: Bool) -> LibrarySignatureEvidence {
		guard let uuid, let id = UUID(uuidString: uuid), LibraryPayload.publishedSnapshot(id) else { return .unknown }
		return LibrarySignatureEvidence.read(directory: LibraryPayload.projection(id), candidate: candidate)
	}
}

struct LibraryEvidenceView: View {
	let uuid: String?
	@State private var evidence: LibrarySignatureEvidence?

	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			if let evidence {
				Label(evidence.heading, systemImage: "doc.text.magnifyingglass").font(.subheadline.weight(.medium))
				.accessibilityIdentifier("library.evidence.\(evidence.rawValue)")
				Text(verbatim: evidence.explanation).font(.footnote).foregroundStyle(.secondary)
			} else { ProgressView() }
		}
		.task(id: uuid) {
			let id = uuid
			evidence = nil
			let answer = await Task.detached(priority: .utility) {
				ImportInspection.displayEvidence(id, candidate: ImportInspection.hasHint(id))
			}.value
			if !Task.isCancelled { evidence = answer }
		}
	}
}
