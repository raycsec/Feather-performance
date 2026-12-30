import Foundation

extension JobRecord {
	func publicState(activeCount: Int) -> PublicTaskState {
		let operation: TaskOperation
		switch kind {
		case .download: operation = .download
		case .importApp: operation = .importApp
		case .sign: operation = .sign
		case .install: operation = .install
		case .export: operation = .export
		}

		let phase: TaskPhase?
		switch status {
		case .running: phase = TaskPhase(rawValue: stage)
		case .succeeded: phase = stage == TaskPhase.handedOff.rawValue ? .handedOff : .completed
		case .failed: phase = .failed
		case .cancelled: phase = .cancelled
		case .interrupted: phase = .interrupted
		}

		let countUnit: TaskCountUnit
		switch unit {
		case .bytes: countUnit = .bytes
		case .items: countUnit = .items
		case .percent: countUnit = .percent
		}
		return PublicTaskState(operation: operation, startedAt: startedAt, phase: phase, unit: countUnit, current: current, total: total, activeCount: activeCount)
	}
}
