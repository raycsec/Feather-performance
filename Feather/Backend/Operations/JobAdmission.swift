import Foundation

enum JobResource: Equatable { case io, sign, deviceInstall }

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
		// The final device-control phase has its own single-flight lane; it must not hold an
		// archive/copy slot or start a second installer on the same connected device.
		while let index = pending.firstIndex(where: { item in
			let ioInUse = active.values.filter { $0 != .deviceInstall }.count
			switch item.resource {
			case .deviceInstall: return !active.values.contains(.deviceInstall)
			case .sign: return ioInUse < limit && !active.values.contains(.sign)
			case .io: return ioInUse < limit
			}
		}) {
			let next = pending.remove(at: index)
			active[next.id] = next.resource
			result.append(next.id)
		}
		return result
	}
}
