import Foundation

enum JobWorkspaceCleaner {
	/// No arbitrary URL/manifest paths are ever used as deletion targets. Only child directories whose
	/// names match a per-attempt workspace created inside this sandbox. Never purge tmp itself, a shared
	/// downloads directory, URLSession staging, a Files provider, signed apps or a library payload.
	private static let prefixes = ["FeatherImport_", "FeatherSigning_", "FeatherInstall_", "FeatherSharedIPA_", "FeatherTweak_", "FeatherDownload_"]

	static func owns(_ name: String) -> Bool {
		guard let prefix = prefixes.first(where: { name.hasPrefix($0) }) else { return false }
		let suffix = String(name.dropFirst(prefix.count))
		guard let id = UUID(uuidString: suffix) else { return false }
		return id.uuidString.lowercased() == suffix.lowercased()
	}

	/// The horizon is anchored to the **launch**, not to the current time; a long-lived process must
	/// never age its own in-flight/exported/served directories into eligibility for cleanup.
	@discardableResult
	static func sweep(root: URL, before cutoff: Date, protectedNames: Set<String> = [], sharedBefore: Date? = nil, fileManager fm: FileManager = .default) -> Int {
		var removed = 0
		let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
		guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
			options: [.skipsHiddenFiles]) else { return 0 }
		for entry in entries {
			let name = entry.lastPathComponent
			let stale = name.hasPrefix("FeatherSharedIPA_") ? (sharedBefore ?? cutoff) : cutoff
			guard owns(name), !protectedNames.contains(name),
				let values = try? entry.resourceValues(forKeys: keys),
				values.isDirectory == true, values.isSymbolicLink == false,
				let changed = values.contentModificationDate, changed < stale
			else { continue }
			// The creation date (when supported) guards against newly copied folders with preserved mtime.
			if let created = try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate, created >= stale {
				continue
			}
			do { try fm.removeItem(at: entry); removed += 1 } catch { continue }
		}
		return removed
	}
}
