import Foundation

enum FeatherMemoryBudget {
	struct Limits {
		let workers: UInt32
		let chunkBytes: UInt32
		var constrained: Bool { workers == 1 }
	}

	private final class WarningWindow: @unchecked Sendable {
		private let lock = NSLock()
		private var until: TimeInterval = 0
		func note(_ now: TimeInterval) { lock.lock(); defer { lock.unlock() }; until = now + 120 }
		func active(_ now: TimeInterval) -> Bool { lock.lock(); defer { lock.unlock() }; return now < until }
	}
	private static let warnings = WarningWindow()

	static func noteMemoryWarning() { warnings.note(ProcessInfo.processInfo.systemUptime) }

	// Call just before admission or allocating buffers. Never cache a byte count.
	enum Stage { case stream, stagingExtraction, snapshotEncoding }
	static func current(_ stage: Stage = .stream) -> Limits {
		let info = ProcessInfo.processInfo
		var adverse = warnings.active(info.systemUptime)
		#if canImport(Darwin)
		adverse = adverse || info.isLowPowerModeEnabled || info.thermalState != .nominal
		#endif
		let available = FMBAvailableBytes(), cores = UInt32(clamping: info.activeProcessorCount)
		let limits: FMBLimits
		switch stage {
		case .stream: limits = FMBSelect(available, cores, adverse ? 1 : 0)
		case .stagingExtraction, .snapshotEncoding:
			limits = FMBIndependentCodecLimits(available, cores, adverse ? 1 : 0)
		}
		return Limits(workers: limits.workers, chunkBytes: limits.chunkBytes)
	}
}
