// Typed task errors: reason codes are stable storage/export identifiers, not UI strings.
import Foundation
#if canImport(FileProvider)
import FileProvider
#endif

func issueText(_ key: String) -> String { NSLocalizedString(key, tableName: "JobIssues", comment: "") }
protocol DiagnosticReasonProviding: Error { var diagnosticReason: DiagnosticReason { get } }

enum DiagnosticReason: String, Codable, CaseIterable, Sendable {
	case workerFailed
	case inboxCapacity
	case schedulerCapacity
	case downloadRetriesEnded,downloadSourceUnavailable,downloadRejected
	case inboxExpired
	case inboxUnavailable
	case incompleteDownload
	case deviceInstallFailure
	case diskFull
	case preflightSpace
	case cloneCopyPermission
	case accessDenied
	case notReadable
	case notWritable
	case fileMissing
	case transportFailure
	case archiveFailure
	case invalidArchive
	case unsafePath
	case unsupportedArchive
	case legacySigningArchive
	case archiveLimit
	case integrityMismatch
	case sourceChanged
	case missingApp
	case multipleApps
	case missingExecutable
	case missingInfo
	case invalidInfo
	case packageLayout
	case providerUnavailable
	case providerAuthentication
	case signingIdentity
	case signingReviewChanged
	case signingFailure
	case credentialUnavailable
	case systemRejected
	case signatureNotDetected
	case signingExpired
	case signingRevoked
	case selfInstall
	case otaIdentity
	case transferExpired
	case libraryUnavailable
	case userCancelled
	case interrupted
	case relaunch
	case resumedTransfer
	case deliveredToSystem
	case finished
	case cleanupSweep
	case journalUnavailable
	case backgroundTimeExpired

	var summary: String {
		switch self {
		case .downloadRetriesEnded:return issueText("Automatic download retries have ended.")
		case .downloadSourceUnavailable:return issueText("No matching system transfer has reconnected.")
		case .downloadRejected:return issueText("The download server rejected the request.")
		case .schedulerCapacity: return issueText("The task queue is full.")
		case .inboxCapacity: return issueText("The download inbox has reached its limit.")
		case .inboxExpired: return issueText("The temporary downloaded package expired.")
		case .inboxUnavailable: return issueText("The downloaded package is not available for import.")
		case .incompleteDownload: return issueText("The server did not deliver a complete package.")
		case .deviceInstallFailure: return issueText("The device installation session did not finish.")
		case .workerFailed: return issueText("The task could not finish.")
		case .diskFull: return issueText("Storage filled up during the task.")
		case .preflightSpace: return issueText("Not enough space to start this stage.")
		case .cloneCopyPermission: return issueText("Cloning is unavailable and a temporary copy was not allowed.")
		case .accessDenied: return issueText("Access was denied.")
		case .notReadable: return issueText("Read access was denied.")
		case .notWritable: return issueText("The destination is not writable.")
		case .fileMissing: return issueText("The selected file is unavailable.")
		case .transportFailure: return issueText("The transfer did not finish.")
		case .archiveFailure: return issueText("Could not read the package or write staging data.")
		case .invalidArchive: return issueText("The ZIP directory is invalid or incomplete.")
		case .unsafePath: return issueText("The archive contains an unsafe or conflicting path.")
		case .legacySigningArchive: return issueText("DEB attachments are not supported for standard signing. Remove the attachment and sign the original app.")
		case .unsupportedArchive: return issueText("This archive format is not supported.")
		case .archiveLimit: return issueText("The archive exceeds a supported limit.")
		case .integrityMismatch: return issueText("Data failed its size or integrity check.")
		case .sourceChanged: return issueText("The source changed while it was being read.")
		case .missingApp: return issueText("No main application was found.")
		case .missingExecutable: return issueText("The main executable is missing or unreadable.")
		case .multipleApps: return issueText("More than one main application was found.")
		case .missingInfo: return issueText("The main application has no Info.plist.")
		case .invalidInfo: return issueText("The main application metadata is unreadable or invalid.")
		case .packageLayout: return issueText("The package layout is not supported.")
		case .providerUnavailable: return issueText("The source device or Files provider is unavailable.")
		case .providerAuthentication: return issueText("The Files provider requires authorization.")
		case .signingReviewChanged: return issueText("The reviewed signing identity or profile changed or is unavailable.")
		case .signingIdentity: return issueText("A valid signing identity is required.")
		case .signingFailure: return issueText("The signer could not finish.")
		case .credentialUnavailable: return issueText("The signing credential is unavailable.")
		case .signatureNotDetected: return issueText("A complete developer-signature candidate was not detected.")
		case .signingExpired: return issueText("The package’s signing authorization has expired.")
		case .signingRevoked: return issueText("The package’s signing authorization is known to be revoked.")
		case .systemRejected: return issueText("The system did not accept the installation request.")
		case .selfInstall: return issueText("Feather cannot replace itself in this session.")
		case .otaIdentity: return issueText("The local transfer identity is unavailable.")
		case .transferExpired: return issueText("The transfer ended before delivery was confirmed.")
		case .libraryUnavailable: return issueText("The stored library version is unavailable.")
		case .userCancelled: return issueText("Task cancelled.")
		case .interrupted: return issueText("Task interrupted.")
		case .relaunch: return issueText("The app stopped before completion.")
		case .resumedTransfer: return issueText("Reconnected to a pending transfer.")
		case .deliveredToSystem: return issueText("Package handed to the system.")
		case .finished: return issueText("Task completed.")
		case .cleanupSweep: return issueText("Checked expired workspaces.")
		case .journalUnavailable: return issueText("Task history is unavailable.")
		case .backgroundTimeExpired: return issueText("Background execution time ended.")
		}
	}
	/// Single-text surfaces such as persisted interruption notices need both
	/// the reason and its actionable guidance; neither comes from the OS error.
	var summaryAndNextStep: String {
		guard let nextStep, !nextStep.isEmpty else { return summary }
		return summary + "\n" + nextStep
	}

	var nextStep: String? {
		switch self {
		case .downloadRetriesEnded,.downloadSourceUnavailable,.downloadRejected:return issueText("Check network access and select the original source again. No source address was saved in task history.")
		case .schedulerCapacity: return issueText("Let queued work finish or cancel an unneeded task before retrying.")
		case .inboxCapacity: return issueText("Finish pending imports or use a smaller package before downloading again.")
		case .inboxExpired: return issueText("Download the original package again.")
		case .inboxUnavailable: return issueText("Unlock the device and return to Feather. Check for a pending import before downloading again.")
		case .incompleteDownload: return issueText("Check the connection and source, then download the complete package again.")
		case .deviceInstallFailure: return issueText("Check the connection, pairing and any message on the device before retrying.")
		case .workerFailed: return issueText("Check the stage below and retry from the original screen.")
		case .diskFull: return issueText("Free space on the destination volume, then retry.")
		case .preflightSpace: return issueText("Free space on the staging volume; compressed size is not the space needed to extract.")
		case .cloneCopyPermission: return issueText("Retry from the same volume as temporary storage if cloning is supported, or allow a temporary full copy if there is enough space.")
		case .accessDenied: return issueText("Unlock the device, select the input again in Files and check that the destination is writable.")
		case .notReadable: return issueText("Unlock the device and select the source again in Files. The source only needs read access.")
		case .notWritable: return issueText("Choose a writable destination. Do not change permissions on a read-only source.")
		case .fileMissing: return issueText("Check that the file still exists and is downloaded, then select it again.")
		case .transportFailure: return issueText("Check the connection and that the source is available, then retry.")
		case .archiveFailure: return issueText("Check the source connection and available device storage, then select the package again.")
		case .invalidArchive: return issueText("Download the original package again or export a new IPA from the build.")
		case .unsafePath: return issueText("Export a clean IPA without duplicate paths, links or parent-directory references.")
		case .legacySigningArchive: return nil // the action is included in the short reason
		case .unsupportedArchive: return issueText("Export one unencrypted, non-split IPA using Store or Deflate.")
		case .archiveLimit: return issueText("Check the number of entries and expanded size; export a smaller package if possible.")
		case .integrityMismatch: return issueText("Use a fresh, complete copy of the original. Do not install this output.")
		case .sourceChanged: return issueText("Wait for the copy or sync to finish, then select the stable file again.")
		case .missingApp: return issueText("Export an IPA containing one main .app directly inside Payload.")
		case .missingExecutable: return issueText("Rebuild the application and ensure the executable named by Info.plist is present in the main bundle.")
		case .multipleApps: return issueText("Export each application as its own IPA with one main .app in Payload.")
		case .missingInfo: return issueText("Rebuild the app and include its Info.plist at the root of the main .app.")
		case .invalidInfo: return issueText("Rebuild with a valid, regular Info.plist containing the bundle identifier and executable name.")
		case .packageLayout: return issueText("Export an IPA, not a ZIP of a wrapper folder. Put the main .app directly in Payload.")
		case .providerUnavailable: return issueText("Reconnect the drive or open the provider in Files, download the file, then select it again.")
		case .providerAuthentication: return issueText("Sign in through the provider in Files, then select the source again.")
		case .signingReviewChanged: return issueText("Reopen the signing review with the current identity and provisioning profile. No new signed version was saved.")
		case .signingIdentity: return issueText("Select your valid certificate and matching provisioning profile for this app and device.")
		case .signingFailure: return issueText("Check the selected profile, certificate validity and original bundle, then retry.")
		case .credentialUnavailable: return issueText("Unlock the device and check your imported signing identity in Settings.")
		case .signatureNotDetected, .signingExpired, .signingRevoked: return issueText("Nothing was submitted to the system. Sign with your own valid identity and matching profile, or export the package without installing.")
		case .systemRejected: return issueText("Check device confirmation, trust and profile eligibility. Use a valid build signed for this device.")
		case .selfInstall: return issueText("Export the package and use a separate authorized installation tool.")
		case .otaIdentity: return issueText("In Installation settings, select your valid system-trusted localhost TLS identity.")
		case .transferExpired: return issueText("Check the device before retrying; installation is not confirmed.")
		case .libraryUnavailable: return issueText("Reimport the original file. Do not use a preview copy for installation.")
		case .userCancelled: return nil
		case .interrupted: return issueText("Check the result before retrying from the original screen.")
		case .relaunch: return issueText("Check the result before retrying from the original screen.")
		case .resumedTransfer: return nil
		case .deliveredToSystem: return nil
		case .finished: return nil
		case .cleanupSweep: return nil
		case .journalUnavailable: return issueText("Unlock the device and check its available storage.")
		case .backgroundTimeExpired: return issueText("Check the result before retrying from the original screen.")
		}
	}

	static func failure(_ error: Error) -> Self {
		if let issue = error as? JobIssue { return issue.reason }
		if let typed = error as? DiagnosticReasonProviding { return typed.diagnosticReason }
		if error is CancellationError { return .userCancelled }
		let e = error as NSError // read only its fixed domain and numeric code, never its userInfo
		switch e.domain {
		case "Feather.InstallEligibility":
			// Local pre-submission evidence only. Neither this domain nor a status
			// checkpoint can stand in for a decision from the device installer.
			switch e.code {
			case 1: return .signatureNotDetected
			case 2: return .signingExpired
			case 3: return .signingRevoked
			default: return .workerFailed
			}
		case "Feather.ArchiveIO":
			// FARResult is a stable ABI shared with the archive scanner, including ZIP64.
			switch e.code {
			case 1: return .invalidArchive
			case 2: return .unsafePath
			case 3: return .unsupportedArchive
			case 4: return .archiveLimit
			case 5: return .diskFull
			case 7: return .integrityMismatch
			case 8: return .userCancelled
			case 9: return .missingApp
			case 10: return .multipleApps
			case 11: return .missingInfo
			case 12: return .packageLayout
			case 13: return .preflightSpace
			case 14: return .invalidInfo
			default: return .archiveFailure
			}
		case NSPOSIXErrorDomain, "Feather.SnapshotIPA":
			switch Int32(exactly: e.code) {
			case ENOSPC, EDQUOT: return .diskFull
			case EACCES, EPERM: return .accessDenied
			case EROFS: return .notWritable
			case ENOENT: return .fileMissing
			case ENODEV, ENXIO, ESTALE: return .providerUnavailable
			case EBADMSG: return .integrityMismatch
			case ECANCELED: return .userCancelled
			default: return .workerFailed
			}
		case NSCocoaErrorDomain:
			switch CocoaError.Code(rawValue: e.code) {
			case .fileWriteOutOfSpace: return .diskFull
			case .fileReadNoPermission: return .notReadable
			case .fileWriteNoPermission, .fileWriteVolumeReadOnly: return .notWritable
			case .fileNoSuchFile, .fileReadNoSuchFile: return .fileMissing
			case .fileReadCorruptFile: return .integrityMismatch
			case .userCancelled: return .userCancelled
			default: return .workerFailed
			}
		#if canImport(FileProvider)
		case NSFileProviderErrorDomain:
			switch NSFileProviderError.Code(rawValue: e.code) {
			case .notAuthenticated: return .providerAuthentication
			case .noSuchItem: return .fileMissing
			default: return .providerUnavailable
			}
		#endif
		case NSURLErrorDomain:
			return e.code == NSURLErrorCancelled ? .userCancelled : .transportFailure
		default: return .workerFailed
		}
	}
}

/// May be returned from an operation instead of retaining a third-party NSError with an arbitrary payload.
struct JobIssue: LocalizedError, Equatable {
	let id: UUID?
	let phase: TaskPhase?
	let reason: DiagnosticReason
	var errorDescription: String? { reason.summary }
	var recoverySuggestion: String? { reason.nextStep }
	init(id: UUID? = nil, phase: TaskPhase? = nil, reason: DiagnosticReason) {
		self.id = id; self.phase = phase; self.reason = reason
	}
	static func safe(_ error: Error) -> Self { error as? Self ?? Self(reason: .failure(error)) }
}

extension JobRecord {
	var visibleIssue: JobIssue? {
		let fallback: DiagnosticReason
		switch status { case .failed: fallback = .workerFailed; case .interrupted: fallback = .interrupted; default: return nil }
		return JobIssue(id: id, phase: TaskPhase(rawValue: stage), reason: terminalReason ?? fallback)
	}
}
