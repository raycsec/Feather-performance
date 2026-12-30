import Foundation

extension JobCenter {
    @MainActor func byteGate(_ id: UUID, stage: TaskPhase) -> ByteSampleGate {
        ByteSampleGate { [weak self] done, total in
            self?.progress(id, stage: stage.rawValue, current: done, total: total, unit: .bytes)
        }
    }

    @MainActor func measuringBytes<T: Sendable>(_ id: UUID, stage: TaskPhase, announce: Bool = true,
                                      run: @MainActor (ByteSampleGate) async throws -> T) async rethrows -> T {
        if announce { progress(id, stage: stage.rawValue) }
        let gate = byteGate(id, stage: stage)
        defer { gate.finish() }
        return try await run(gate)
    }
}
