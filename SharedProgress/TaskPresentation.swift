// Shared by the app and its widget extension. The public model deliberately cannot
// contain filenames, device identifiers, server URLs, certificate names or errors.
import Foundation

enum TaskOperation: String, Codable, Hashable {
	case download, importApp, inspectFolder, packagePreparation, sign, install, export

	var title: String {
		switch self {
		case .download: return TaskWords.text("Download")
		case .importApp: return TaskWords.text("Import")
		case .inspectFolder: return TaskWords.text("Inspecting app folder")
        case .packagePreparation: return TaskWords.text("Packaging")
		case .sign: return TaskWords.text("Signing")
		case .install: return TaskWords.text("Installation")
		case .export: return TaskWords.text("Export")
		}
	}

	var symbol: String {
		switch self {
		case .download: return "arrow.down.circle"
		case .importApp: return "tray.and.arrow.down"
		case .inspectFolder: return "magnifyingglass"
        case .packagePreparation: return "shippingbox"
		case .sign: return "signature"
		case .install: return "square.and.arrow.down"
		case .export: return "square.and.arrow.up"
		}
	}
}

enum TaskPhase: String, Codable, Hashable {
    case awaitingUpdate = "Awaiting update"
    case inspectingFolder = "Inspecting app folder"
	case waitingImport = "Received — waiting to import"
	case waitingNetwork = "Waiting for network retry"
	case waitingForSlot = "Waiting for a slot"
	case verifyingLibrary = "Verifying stored data"
	case streamingImport = "Importing directly to library"
	case preparing = "Preparing", downloading = "Downloading", reading = "Reading"
	case extracting = "Extracting", checking = "Checking signature", optimizing = "Optimizing storage"
	case saving = "Saving", copying = "Preparing signing copy", signing = "Signing"
	case readingMainResources = "Reading main bundle resources", finishingSignature = "Finishing signature"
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

struct PublicTaskEstimate: Codable, Hashable {
	let unitsPerSecond: Double
	// No denominator (e.g. chunked HTTP) still permits factual byte/item throughput.
	let remainingSeconds: Double?
}

extension TaskWords {
	static func format(_ key: String, _ value: String) -> String {
		String(format: text(key), value)
	}

	static func duration(_ interval: TimeInterval) -> String {
		guard interval.isFinite, interval < Double(Int64.max) else { return "—" }
		let seconds = Int64(max(0, interval))
		if seconds >= 3600 { return String(format: "%lld:%02lld:%02lld", seconds / 3600, (seconds / 60) % 60, seconds % 60) }
		return String(format: "%lld:%02lld", seconds / 60, seconds % 60)
	}
}

struct PublicTaskState: Codable, Hashable {
	let operation: TaskOperation
	let startedAt: Date
	let phase: TaskPhase?
	let unit: TaskCountUnit
	let current: Int64?
	let total: Int64?
	let activeCount: Int
	var estimate: PublicTaskEstimate?
    // An optional non-sensitive timestamp, not an always-on timer or grant.
    // Older public snapshots decode without it. Never renew on unrelated jobs.
    var lastObservation: Date? = nil

    var staleDeadline: Date? {
        guard terminalSymbol == nil, phase != .awaitingUpdate,let time=lastObservation else { return nil }
        return time.addingTimeInterval(current == nil ? 120 : 15)
    }
    func isDisplayStale(at time:Date) -> Bool {
        staleDeadline.map { time >= $0 } ?? false
    }
    func displaySnapshot(at time:Date) -> PublicTaskState {
        guard isDisplayStale(at:time) else { return self }
        let visible:TaskPhase?
        // Explicit waits are still waits (not a failed or completed job).
        switch phase {
        case .waiting?,.waitingImport?,.waitingNetwork?,.waitingForSlot?: visible=phase
        default: visible = .awaitingUpdate
        }
        return Self(operation:operation,startedAt:startedAt,phase:visible,unit:unit,
                    current:nil,total:nil,activeCount:activeCount)
    }


	var exactMeasurement: String? {
		guard unit == .bytes, let current, current >= 0 else { return measurement }
		let counts = total.flatMap { $0 >= current && $0 > 0 ? "\(current.formatted()) / \($0.formatted())" : nil } ?? current.formatted()
		return TaskWords.format("%@ bytes", counts)
	}

	var sampleSpeed: String? {
		guard let rate = estimate?.unitsPerSecond, rate.isFinite, rate > 0 else { return nil }
		switch unit {
		case .bytes:
			let n = rate.rounded()
			let bytes = n >= Double(Int64.max) ? Int64.max : Int64(n)
			return TaskWords.format("%@/s", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
		case .items:
			return TaskWords.format("%@ items/s", rate.formatted(.number.precision(.fractionLength(1))))
		case .percent:
			guard let total, total > 0 else { return nil }
			return TaskWords.format("%@/s", TaskWords.percent(rate / Double(total)))
		}
	}

	var sampleETA: String? {
		guard let eta = estimate?.remainingSeconds, eta.isFinite, eta > 0 else { return nil }
		return TaskWords.format("Est. stage left %@", TaskWords.duration(eta.rounded(.up)))
	}


    /// Only closed states can linger after the activity ends. A previous
    /// byte counter is a phase measurement, not the final installation result.
    var terminalSymbol: String? {
        switch phase {
        case .completed: return "checkmark.circle"
        case .handedOff: return "arrow.up.forward.circle"
        case .failed: return "exclamationmark.circle"
        case .cancelled: return "xmark.circle"
        case .interrupted: return "pause.circle"
        default: return nil
        }
    }

    func terminalActivitySnapshot() -> Self? {
        guard terminalSymbol != nil else { return nil }
        return Self(operation: operation, startedAt: startedAt, phase: phase, unit: unit,
                    current: nil, total: nil, activeCount: 0, estimate: nil)
    }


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
