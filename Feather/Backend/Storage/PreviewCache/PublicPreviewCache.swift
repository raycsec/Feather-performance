// Only metadata-stripped artwork derived from the app bundle or a regular PNG
// already in a user-visible library bundle may enter this cache. Never pass
// network responses, authorization URLs, job records, IPA contents or keys.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum PreviewCategory: String, Codable, CaseIterable, Sendable {
	case library, bundled
}

struct PreviewUsage: Sendable {
	var files = 0, missing = 0
	var logical: UInt64 = 0, allocated: UInt64 = 0
}

struct PreviewClearResult: Sendable {
	let measuredUnlinkedAllocation: UInt64
	// Whole-volume free space can change independently of Feather.
	let volumeChange: Int64?
}
actor PublicPreviewCache {
	static let shared = PublicPreviewCache(documents: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
		support: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])

	private struct Ref: Codable {
		let category: PreviewCategory, blob: String, digest: String
		let created: Date
	}
	private struct Catalog: Codable {
		let version: Int
		var refs: [String: Ref] = [:]
		// Persist before the first rename; replay is idempotent even if the
		// process is killed after capturing a user-replaced item.
		var pending: [String: String] = [:]
	}
	enum Failure: Error, LocalizedError {
		case busy, unavailable, catalog
		var errorDescription: String? {
			switch self {
			case .busy: return NSLocalizedString("This category is in use. Try again after the preview finishes.", comment: "")
			case .unavailable: return NSLocalizedString("The cache folder is unavailable. Other files were left untouched.", comment: "")
			case .catalog: return NSLocalizedString("The private cache catalog is unreadable. Existing files were preserved.", comment: "")
			}
		}
	}
	private let documents: URL, home: URL
	private var catalog = Catalog(version: 1)
	private var loaded = false
	private var inUse: [PreviewCategory: Int] = [:]
	private var flights: [String: Task<Data?, Never>] = [:]
	private let fileLimit = 1024 * 1024
	private let maxRefs = 2048
	private let folder = "Feather Cache"

	init(documents: URL, support: URL) {
		self.documents = documents
		home = support.appendingPathComponent("FeatherPreviewCatalog-v1", isDirectory: true)
	}

	nonisolated static func digest(_ d: Data) -> String {
		var hex = [CChar](repeating: 0, count: 65)
		d.withUnsafeBytes { fpc_digest($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &hex) }
		return String(cString: hex)
	}
	private nonisolated static func data(fd: Int32, name: String, limit: Int) -> Data? {
		var count = 0
		guard let p = fpc_read(fd, name, limit, &count) else { return nil }
		return Data(bytesNoCopy: p, count: count, deallocator: .free)
	}

	// The untrusted bundle plist / Core Data icon name is just a basename hint.
	// Pin directory descriptors below the Documents anchor, then read one bounded
	// ordinary, single-link file. No symlink, external source or path traversal.
	nonisolated static func libraryPNG(app: URL, iconName: String?, documents: URL,
		support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) -> Data? {
		guard let name = iconName, !name.isEmpty, name != ".", name != "..",
		      !name.contains("/"), !name.utf8.contains(0), name.utf8.count <= 180 else { return nil }
		let path = app.standardizedFileURL.pathComponents
		let root = documents.standardizedFileURL.pathComponents
		let privateRoot = support.standardizedFileURL.pathComponents
		let anchor: URL, relative: [String], cap: Int
		if path.starts(with: root), path.count == root.count + 3 {
			relative = Array(path.dropFirst(root.count)); anchor = documents; cap = 4 * 1024 * 1024
			guard ["Signed", "Unsigned"].contains(relative[0]), UUID(uuidString: relative[1]) != nil else { return nil }
		} else if path.starts(with: privateRoot), path.count == privateRoot.count + 4 {
			relative = Array(path.dropFirst(privateRoot.count)); anchor = support; cap = 2 * 1024 * 1024
			guard relative[0] == "FeatherLibraryViews-v1", relative[1] == "views",
			      UUID(uuidString: relative[2]) != nil else { return nil }
		} else { return nil }
		guard relative.last?.lowercased().hasSuffix(".app") == true else { return nil }
		let fd = fpc_directory(anchor.path, relative.joined(separator: "/"), 0)
		guard fd >= 0 else { return nil }
		defer { _ = close(fd) }
		let stem = name.lowercased().hasSuffix(".png") ? String(name.dropLast(4)) : name
		for suffix in [".png", "@2x.png", "@3x.png", "@2x~ipad.png", "~ipad.png"] {
			if let source = data(fd: fd, name: stem + suffix, limit: cap),
			   source.starts(with: [137,80,78,71,13,10,26,10]) { return source }
		}
		return nil
	}

	private func prepare() throws {
		if loaded { return }
		let fm = FileManager.default
		try fm.createDirectory(at: home, withIntermediateDirectories: true)
		var values = URLResourceValues(); values.isExcludedFromBackup = true
		var url = home; try? url.setResourceValues(values)
		#if os(iOS)
		try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
		                     ofItemAtPath: home.path)
		#endif
		let index = home.appendingPathComponent("catalog.json")
		do {
			guard let n = try fm.attributesOfItem(atPath: index.path)[.size] as? NSNumber,
			      n.intValue <= 4 * 1024 * 1024 else { throw Failure.catalog }
			let c = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: index))
			guard c.version == 1, c.refs.count <= maxRefs, c.pending.count <= maxRefs * 2,
			      c.refs.values.allSatisfy({ valid($0.blob, $0.digest) }),
			      c.pending.allSatisfy({ valid($0.key, $0.value) }) else { throw Failure.catalog }
			catalog = c
		} catch let e as CocoaError where e.code == .fileNoSuchFile || e.code == .fileReadNoSuchFile {
			// New installation, not an unreadable store. Unknown Files objects
			// without this private ownership record are never adopted or erased.
		} catch { throw Failure.catalog }
		// Only pre-publication writes in this private, cache-only folder.
		for u in (try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? [] {
			let s = u.lastPathComponent
			if s.hasPrefix("write-"), UUID(uuidString: String(s.dropFirst(6))) != nil {
				try? fm.removeItem(at: u)
			}
		}
		loaded = true
		try drain()
	}

	private func valid(_ blob: String, _ digest: String) -> Bool {
		blob.hasSuffix(".png") && UUID(uuidString: String(blob.dropLast(4))) != nil &&
		digest.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
	}
	private func save(_ c: Catalog) throws {
		guard c.pending.count <= maxRefs * 2 else { throw Failure.unavailable }
		let d = try JSONEncoder().encode(c)
		#if os(iOS)
		try d.write(to: home.appendingPathComponent("catalog.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
		#else
		try d.write(to: home.appendingPathComponent("catalog.json"), options: .atomic)
		#endif
		catalog = c
	}

	private func indexed(_ ref: Ref, pool: Int32) -> Data? {
		guard let bytes = Self.data(fd: pool, name: ref.blob, limit: fileLimit),
		      Self.digest(bytes) == ref.digest else { return nil }
		return bytes
	}

	func image(category: PreviewCategory, key: String, render: @escaping @Sendable () -> Data?) async -> Data? {
		let input = category.rawValue + ":" + Self.digest(Data(key.utf8))
		// Storage failure must never hide an app icon: render from the trusted
		// source into memory; do not consume unauthenticated disk bytes.
		do { try prepare() } catch { return await Task.detached(priority: .utility, operation: render).value }
		let pool = fpc_directory(documents.path, folder + "/Previews", 1)
		guard pool >= 0 else { return await Task.detached(priority: .utility, operation: render).value }
		let hit = catalog.refs[input].flatMap { indexed($0, pool: pool) }
		_ = close(pool)
		if let hit { return hit }
		while flights.count >= 2, flights[input] == nil, let active = flights.values.first {
			if Task.isCancelled { return nil }
			_ = await active.value
			await Task.yield()
		}
		if let existing = flights[input] { return await existing.value }
		inUse[category, default: 0] += 1
		let task = Task.detached(priority: .utility, operation: render)
		flights[input] = task
		defer { flights[input] = nil; inUse[category, default: 1] -= 1 }
		guard let bytes = await task.value, bytes.count <= fileLimit else { return nil }
		let digest = Self.digest(bytes)
		// Reopen after suspend: Files may have moved/replaced the directory.
		let live = fpc_directory(documents.path, folder + "/Previews", 1)
		guard live >= 0 else { return bytes }
		defer { _ = close(live) }
		do {
			let reusable = catalog.refs.values.first { $0.digest == digest && indexed($0, pool: live) == bytes }
			let name = reusable?.blob ?? UUID().uuidString + ".png"
			var next = catalog
			var retired = [Ref]()
			if let old = next.refs.removeValue(forKey: input) { retired.append(old) }
			if next.refs.count >= maxRefs {
				// Never evict an active source key; other refs keep their shared blob.
				guard let first = next.refs.filter({ flights[$0.key] == nil })
					.min(by: { $0.value.created < $1.value.created }) else { return bytes }
				retired.append(first.value); next.refs[first.key] = nil
			}
			next.refs[input] = Ref(category: category, blob: name, digest: digest, created: Date())
			for old in retired where !next.refs.values.contains(where: { $0.blob == old.blob }) {
				next.pending[old.blob] = old.digest
			}
			// Journal the intended blob before publication. A crash here leaves
			// a missing cache entry that rebuilds on demand, not an orphan key.
			try save(next)
			if reusable == nil {
				let work = "write-" + UUID().uuidString
				var file = home.appendingPathComponent(work)
				defer { try? FileManager.default.removeItem(at: file) }
				try bytes.write(to: file, options: .withoutOverwriting)
				// Set on our private object, never through a user-replaceable
				// Files pathname. Backup exclusion survives the same-volume move.
				var resources = URLResourceValues(); resources.isExcludedFromBackup = true
				try? file.setResourceValues(resources)
				let privateFD = fpc_directory(home.path, "", 0)
				guard privateFD >= 0 else { return bytes }
				defer { _ = close(privateFD) }
				guard fpc_move_exclusive(privateFD, work, live, name) == 0 else { return bytes }
			}
			try drain()
		} catch { /* ENOSPC, protected catalog or external edits: memory fallback */ }
		return bytes
	}

	func remainingLeaseCount(_ category: PreviewCategory) -> Int { inUse[category, default: 0] }
	func estimatedReclaim(_ category: PreviewCategory) throws -> UInt64 {
		try prepare()
		guard inUse[category, default: 0] == 0 else { throw Failure.busy }
		let fd = fpc_directory(documents.path, folder + "/Previews", 1)
		guard fd >= 0 else { throw Failure.unavailable }
		defer { _ = close(fd) }
		let others = Set(catalog.refs.values.filter { $0.category != category }.map(\.blob))
		var counted = Set<String>(), result: UInt64 = 0
		for ref in catalog.refs.values where ref.category == category && !others.contains(ref.blob) {
			guard counted.insert(ref.blob).inserted, indexed(ref, pool: fd) != nil else { continue }
			var l: UInt64 = 0, a: UInt64 = 0
			if fpc_usage(fd, ref.blob, &l, &a) == 0 { result += a }
		}
		return result
	}
	private func freeSpace() -> Int64? {
		let attrs = try? FileManager.default.attributesOfFileSystem(forPath: documents.path)
		return (attrs?[.systemFreeSize] as? NSNumber)?.int64Value
	}
	@discardableResult func clear(_ category: PreviewCategory) throws -> PreviewClearResult {
		try prepare()
		guard inUse[category, default: 0] == 0 else { throw Failure.busy }
		var next = catalog
		let retired = next.refs.values.filter { $0.category == category }
		next.refs = next.refs.filter { $0.value.category != category }
		let keep = Set(next.refs.values.map(\.blob))
		for old in retired where !keep.contains(old.blob) { next.pending[old.blob] = old.digest }
		let before = freeSpace()
		try save(next)
		let bytes = try drain(measuring: Set(retired.map(\.blob)).subtracting(keep))
		let after = freeSpace()
		return PreviewClearResult(measuredUnlinkedAllocation: bytes, volumeChange: before.flatMap { a in after.map { $0 - a } })
	}

	// Replayed on cold load and explicit reclaim. The atomically captured
	// object is private during validation. A changed Files object is restored
	// under its old name, or preserved visibly in Recovered Items if occupied.
	@discardableResult private func drain(measuring: Set<String> = []) throws -> UInt64 {
		guard !catalog.pending.isEmpty else { return 0 }
		var removed: UInt64 = 0
		let pool = fpc_directory(documents.path, folder + "/Previews", 1)
		let q = fpc_directory(home.path, "Quarantine", 1)
		let r = fpc_directory(documents.path, folder + "/Recovered Items", 1)
		defer { for fd in [pool,q,r] where fd >= 0 { _ = close(fd) } }
		guard pool >= 0, q >= 0, r >= 0 else { throw Failure.unavailable }
		var next = catalog
		let keep = Set(next.refs.values.map(\.blob))
		for (name, digest) in catalog.pending {
			var actual: UInt64 = 0
			if keep.contains(name) || fpc_reclaim_measured(pool, q, r, name, digest, UUID().uuidString + ".preserved", &actual) == 0 {
				if measuring.contains(name) { removed += actual }
				next.pending[name] = nil
			}
		}
		try save(next)
		if !next.pending.isEmpty { throw Failure.unavailable }
		return removed
	}

	func reclaim() throws { try prepare(); try drain() }
	func folderURL() throws -> URL {
		try prepare()
		let fd = fpc_directory(documents.path, folder + "/Previews", 1)
		guard fd >= 0 else { throw Failure.unavailable }
		_ = close(fd)
		return documents.appendingPathComponent(folder, isDirectory: true)
	}
	func usage() throws -> ([PreviewCategory: PreviewUsage], PreviewUsage, PreviewUsage) {
		try prepare()
		let fd = fpc_directory(documents.path, folder + "/Previews", 1)
		guard fd >= 0 else { throw Failure.unavailable }
		defer { _ = close(fd) }
		func totals(_ names: Set<String>) -> PreviewUsage {
			var u = PreviewUsage()
			for n in names {
				var l: UInt64 = 0, a: UInt64 = 0
				if fpc_usage(fd, n, &l, &a) == 0 { u.files += 1; u.logical += l; u.allocated += a }
				else { u.missing += 1 }
			}
			return u
		}
		let byKind = Dictionary(uniqueKeysWithValues: PreviewCategory.allCases.map { cat in
			(cat, totals(Set(catalog.refs.values.filter { $0.category == cat }.map(\.blob))))
		})
		let indexed = totals(Set(catalog.refs.values.map(\.blob)))
		// Unowned/edited/recovered files remain user-managed in Files. Only
		// measure direct regular files, without traversing foreign directories.
		let recovered = fpc_directory(documents.path, folder + "/Recovered Items", 0)
		defer { if recovered >= 0 { _ = close(recovered) } }
		var all = PreviewUsage()
		for d in [fd, recovered] where d >= 0 {
			var n: UInt64 = 0, l: UInt64 = 0, a: UInt64 = 0
			guard fpc_totals(d, &n, &l, &a) == 0 else { throw Failure.unavailable }
			all.files += Int(clamping: n); all.logical += l; all.allocated += a
		}
		// Files may change between the two stat passes.
		all.files = max(0, all.files - indexed.files)
		all.logical -= min(all.logical, indexed.logical)
		all.allocated -= min(all.allocated, indexed.allocated)
		return (byKind, indexed, all)
	}
}
