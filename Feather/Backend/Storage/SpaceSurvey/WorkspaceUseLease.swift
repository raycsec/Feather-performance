import Foundation

/// Process-local ownership, including an OTA archive still serving byte ranges
/// after UI handoff. Contains only app-generated attempt basenames; not persisted.
final class WorkspaceUseLease: @unchecked Sendable {
	private static let lock = NSLock()
	private static var users: [String: Int] = [:]
	private var key: String?

	init(_ name: String) {
		guard JobWorkspaceCleaner.owns(name) else { return }
		Self.lock.lock(); defer { Self.lock.unlock() }
		key = name; Self.users[name, default: 0] += 1
	}
	static var active: Set<String> {
		lock.lock(); defer { lock.unlock() }
		return Set(users.keys)
	}
	func release() {
		Self.lock.lock(); defer { Self.lock.unlock() }
		guard let k = key, let n = Self.users[k] else { return }
		key = nil
		if n <= 1 { Self.users[k] = nil } else { Self.users[k] = n - 1 }
	}
	deinit { release() }
}
