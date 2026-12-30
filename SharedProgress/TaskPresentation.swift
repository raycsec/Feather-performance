// Shared by the app and its widget extension. The public model deliberately cannot
// contain filenames, device identifiers, server URLs, certificate names or errors.
import Foundation

enum TaskOperation: String, Codable, Hashable {
	case download, importApp, sign, install, export

	var title: String {
		switch self {
		case .download: return TaskWords.text("Download")
		case .importApp: return TaskWords.text("Import")
		case .sign: return TaskWords.text("Signing")
		case .install: return TaskWords.text("Installation")
		case .export: return TaskWords.text("Export")
		}
	}

	var symbol: String {
		switch self {
		case .download: return "arrow.down.circle"
		case .importApp: return "tray.and.arrow.down"
		case .sign: return "signature"
		case .install: return "square.and.arrow.down"
		case .export: return "square.and.arrow.up"
		}
	}
}

enum TaskPhase: String, Codable, Hashable {
	case preparing = "Preparing", downloading = "Downloading", reading = "Reading"
	case extracting = "Extracting", checking = "Checking signature", optimizing = "Optimizing storage"
	case saving = "Saving", copying = "Preparing signing copy", signing = "Signing"
	case packaging = "Packaging", exporting = "Exporting", waiting = "Waiting for confirmation"
	case sendingManifest = "Sending manifest", sendingPackage = "Sending package", installing = "Installing"
	case handedOff = "Handed to system", completed = "Completed"
	case failed = "Failed", cancelled = "Cancelled", interrupted = "Interrupted"
}

enum TaskCountUnit: String, Codable, Hashable { case bytes, items, percent }

enum TaskWords {
	static func text(_ key: String) -> String {
		NSLocalizedString(key, tableName: "TaskProgress", comment: "")
	}

	static func percent(_ fraction: Double) -> String {
		fraction.formatted(.percent.precision(.fractionLength(1)))
	}
}

struct PublicTaskState: Codable, Hashable {
	let operation: TaskOperation
	let phase: TaskPhase?
	let unit: TaskCountUnit
	let current: Int64?
	let total: Int64?
	let activeCount: Int

	var heading: String { phase.map { TaskWords.text($0.rawValue) } ?? operation.title }

	var fraction: Double? {
		guard let current, current >= 0, let total, total > 0, current <= total else { return nil }
		return Double(current) / Double(total)
	}

	var percent: String? { fraction.map(TaskWords.percent) }

	// A real count may be known even when the denominator is not.
	var measurement: String? {
		guard let current, current >= 0, unit != .percent else { return nil }
		func format(_ value: Int64) -> String {
			unit == .bytes ? ByteCountFormatter.string(fromByteCount: value, countStyle: .file) : value.formatted()
		}
		let counts = total.flatMap { $0 > 0 ? "\(format(current)) / \(format($0))" : nil } ?? format(current)
		return unit == .items ? String(format: TaskWords.text("%@ items"), counts) : counts
	}

	var additionalCountLabel: String? {
		guard activeCount > 1 else { return nil }
		return String(format: TaskWords.text("%lld other active"), Int64(activeCount - 1))
	}
}

#if os(iOS) && canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit

@available(iOS 16.1, *)
struct FeatherTaskAttributes: ActivityAttributes {
	typealias ContentState = PublicTaskState
}
#endif
