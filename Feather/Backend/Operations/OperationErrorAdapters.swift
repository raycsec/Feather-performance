// Convert concrete pipeline errors before any presentation. Unknown third-party
// errors stay unknown; never infer a failure from localized text or userInfo.
import Foundation

extension ArchiveIdentityError: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason {
		switch self {
		case .changed: return .sourceChanged
		case .invalidReceipt: return .integrityMismatch
		case .unavailable: return .archiveFailure
		case .reservationClosed: return .workerFailed
		}
	}
}
extension InstallSessionFailure: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason {
		switch self {
		case .unsafeSelfInstall: return .selfInstall
		case .missingBundle: return .libraryUnavailable
		case .rejectedBySystem: return .systemRejected
		case .transferExpired: return .transferExpired
		}
	}
}
extension SigningFileHandlerError: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason {
		switch self {
		case .standardSigningRequired, .missingCertifcate: return .signingIdentity
		case .infoPlistNotFound: return .invalidInfo
		case .appNotFound: return .missingApp
		default: return .signingFailure
		}
	}
}
extension LibraryPayload.Problem: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason {
		switch self { case .invalid: return .invalidInfo; default: return .libraryUnavailable }
	}
}
extension ImportInspection.Failure: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason {
		switch self {
		case .invalidPayload: return .packageLayout
		case .missingApp: return .missingApp
		case .multipleApps: return .multipleApps
		case .unreadableInfo: return .invalidInfo
		case .missingExecutable: return .missingExecutable
		}
	}
}
extension CredentialError: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason { .credentialUnavailable }
}
extension OTATransportError: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason {
		switch self {
		case .identity: return .otaIdentity
		case .metadata: return .invalidInfo
		default: return .transportFailure
		}
	}
}

extension InboxError: DiagnosticReasonProviding {
	var diagnosticReason: DiagnosticReason {
		switch self {
		case .capacity: return .inboxCapacity
		case .partialTransfer: return .incompleteDownload
        case .webPageResponse: return .downloadWebPage
		case .invalid, .busy, .unavailable, .conflict: return .inboxUnavailable
		}
	}
}

extension SnapshotRestoreIntegrity: DiagnosticReasonProviding {
    var diagnosticReason: DiagnosticReason { .snapshotIntegrity }
}
extension SnapshotGenerationChanged: DiagnosticReasonProviding {
    var diagnosticReason: DiagnosticReason { .snapshotGenerationChanged }
}
extension LegacySigningAdmission.InvalidBundleInfo: DiagnosticReasonProviding {
    var diagnosticReason: DiagnosticReason { .signingCopyInvalidInfo }
}
