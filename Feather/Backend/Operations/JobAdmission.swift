import Foundation

enum JobResource: Equatable { case io, sign }

/// These limits are process-wide; the signing engine is non-reentrant. Thermal/low-power/memory
/// pressure reduces admission, never preempts an existing writer. A blocked sign must not stall
/// eligible I/O behind it. Eligible waiters of the same class retain FIFO order.
struct JobAdmission {
	private(set) var active: [UUID: JobResource] = [:]
	private(set) var pending: [(id: UUID, resource: JobResource)] = []

	mutating func enqueue(_ id: UUID, resource: JobResource) -> Bool {
		guard active[id] == nil, !pending.contains(where: { $0.id == id }) else { return false }
		pending.append((id, resource))
		return true
	}

	mutating func withdraw(_ id: UUID) { pending.removeAll { $0.id == id } }
	mutating func release(_ id: UUID) { active.removeValue(forKey: id) }

	mutating func admit(constrained: Bool) -> [UUID] {
		var result: [UUID] = []
		let limit = constrained ? 1 : 2
		while active.count < limit {
			guard let index = pending.firstIndex(where: {
				$0.resource == .io || !active.values.contains(.sign)
			}) else { break }
			let next = pending.remove(at: index)
			active[next.id] = next.resource
			result.append(next.id)
		}
		return result
	}
}
