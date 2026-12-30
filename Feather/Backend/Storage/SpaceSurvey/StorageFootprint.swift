// Read-only, descriptor-relative accounting. No selectable path is accepted by
// any deletion API. Never open a credential, manifest payload, IPA or user file.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum StorageRegion: String, CaseIterable, Sendable {
	case objects, metadata, oldImports, oldSigned, exports, activeWork, recentWork, staleWork, credentials, downloadInbox
}
struct StorageBytes: Sendable {
	var logical: UInt64 = 0
	var allocated: UInt64 = 0
	var paths: UInt64 = 0
	var partial = false
}
struct StorageFootprint: Sendable {
	var regions: [StorageRegion: StorageBytes] = [:]
	var leasedWorkspaces = 0
	var observedStale = 0
	var inboxSlots = 0, inboxDrafts = 0
	var partial = false
	subscript(_ r: StorageRegion) -> StorageBytes { regions[r] ?? StorageBytes() }
}

/// st_blocks is measured allocation, never claimed to be exclusively reclaimable
/// APFS extents. Canonical CAS objects are visited once; skip every ref/added
/// hardlink namespace. For other trees also count an inode's blocks only once.
private struct Inode: Hashable { let dev: UInt64, ino: UInt64 }
struct StorageFootprintScan {
	let documents: URL, support: URL, temporary: URL
	let leases: Set<String>, staleBefore: Date
	private var out = StorageFootprint(), hardlinks = Set<Inode>(), visited = 0
	private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

	init(documents: URL, support: URL, temporary: URL, leases: Set<String>, staleBefore: Date) {
		self.documents = documents; self.support = support; self.temporary = temporary
		self.leases = leases; self.staleBefore = staleBefore
	}

	func measure() async throws -> StorageFootprint {
		let scan = self
		let task = Task.detached(priority: .utility) {
			var worker = scan
			try worker.walkRoots()
			return worker.out
		}
		return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
	}

	private mutating func check() throws {
		visited += 1
		if visited % 256 == 0 {
			try Task.checkCancellation()
			// Streaming batches of stat calls; do not retain path lists or saturate
			// a foreground install. Once cancelled, release all open FDs via defer.
			usleep(1000)
		}
	}
	private mutating func incomplete(_ r: StorageRegion) {
		out.partial = true; out.regions[r, default: StorageBytes()].partial = true
	}
	private mutating func account(_ s: stat, _ r: StorageRegion) {
		guard s.st_size >= 0 && s.st_blocks >= 0 else { incomplete(r); return }
		out.regions[r, default: StorageBytes()].paths += 1
		let (logical, overflow) = out[r].logical.addingReportingOverflow(UInt64(s.st_size))
		if overflow { incomplete(r) } else { out.regions[r, default: StorageBytes()].logical = logical }
		if s.st_nlink > 1 {
			let identity = Inode(dev: UInt64(truncatingIfNeeded: s.st_dev), ino: UInt64(s.st_ino))
			if hardlinks.contains(identity) { return }
			if hardlinks.count >= 500_000 { incomplete(r); return } // explicit partial rather than double count
			hardlinks.insert(identity)
		}
		out.regions[r, default: StorageBytes()].allocated += UInt64(s.st_blocks) * 512
	}

	// Directory stream borrows its own description, not the caller's offset.
	private static func children(_ fd: Int32, _ body: (String) throws -> Void) throws -> Bool {
		let copy = openat(fd, ".", flags)
		guard copy >= 0 else { return false }
		guard let d = fdopendir(copy) else { _ = close(copy); return false }
		defer { closedir(d) }
		while true {
			errno = 0
			guard let e = readdir(d) else { return errno == 0 }
			guard let n = withUnsafePointer(to: &e.pointee.d_name, {
				$0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingUTF8: $0) }
			}) else { return false }
			if n != "." && n != ".." { try body(n) }
		}
	}
	private mutating func descend(_ fd: Int32, _ name: String, region: StorageRegion, depth: Int = 0) throws {
		try check()
		guard depth < 100 else { incomplete(region); return }
		var s = stat()
		guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else {
			if errno != ENOENT { incomplete(region) }; return
		}
		let type = s.st_mode & mode_t(S_IFMT)
		if type == mode_t(S_IFREG) { account(s, region); return }
		guard type == mode_t(S_IFDIR) else { return } // no symbolic links, FIFOs, sockets or devices
		let child = openat(fd, name, Self.flags)
		guard child >= 0 else { if errno != ENOENT { incomplete(region) }; return }
		defer { _ = close(child) }
		let ok = try Self.children(child) { n in try descend(child, n, region: region, depth: depth+1) }
		if !ok { incomplete(region) }
	}

	private mutating func cas(_ supportFD: Int32) throws {
		let c = openat(supportFD, "FeatherBundleSnapshots-v1", Self.flags)
		guard c >= 0 else { if errno != ENOENT { incomplete(.objects); incomplete(.metadata) }; return }
		defer { _ = close(c) }
		// Canonical physical pool only, one path per digest. Never traverse
		// refs, rollback hardlinks, trash or partially published transactions.
		try descend(c, "objects", region: .objects)
		try descend(c, "hints", region: .metadata)
		let ok = try Self.children(c) { version in
			try check()
			guard UUID(uuidString: version) != nil else { return }
			let v = openat(c, version, Self.flags)
			guard v >= 0 else { if errno != ENOENT { incomplete(.metadata) }; return }
			defer { _ = close(v) }
			try descend(v,"catalog-v1",region:.metadata)
			for name in ["manifest", "seal", "summary"] {
				var s = stat()
				if fstatat(v, name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) {
					account(s, .metadata)
				}
			}
		}
		if !ok { incomplete(.metadata) }
	}

	// The transfer owner's scan() can recover or expire data; the storage screen
	// must NOT call it. No payload/receipt is opened, no task ID leaves the scan.
	private mutating func inbox(_ supportFD: Int32) throws {
		let root = openat(supportFD, "FeatherDownloadInbox-v1", Self.flags)
		guard root >= 0 else { if errno != ENOENT { incomplete(.downloadInbox) }; return }
		defer { _ = close(root) }
		let ok = try Self.children(root) { name in
			let draft = name.hasPrefix(".incoming-")
			let token = draft ? String(name.dropFirst(10)) : name
			var s = stat()
			if let id = UUID(uuidString: token), id.uuidString == token,
			   fstatat(root, name, &s, AT_SYMLINK_NOFOLLOW) == 0,
			   s.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
				if draft { out.inboxDrafts += 1 } else { out.inboxSlots += 1 }
			}
			try descend(root, name, region: .downloadInbox)
		}
		if !ok { incomplete(.downloadInbox) }
	}

	private mutating func work(_ tempFD: Int32) throws {
		let cutoff = staleBefore.timeIntervalSince1970
		let ok = try Self.children(tempFD) { name in
			try check()
			guard JobWorkspaceCleaner.owns(name) else { return }
			var s = stat()
			guard fstatat(tempFD, name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return }
			#if canImport(Darwin)
			let old = Double(s.st_mtimespec.tv_sec) < cutoff && Double(s.st_birthtimespec.tv_sec) < cutoff
			#else
			let old = Double(s.st_mtim.tv_sec) < cutoff && Double(s.st_ctim.tv_sec) < cutoff
			#endif
			let r: StorageRegion
			if leases.contains(name) { r = .activeWork; out.leasedWorkspaces += 1 }
			else if old { r = .staleWork; out.observedStale += 1 }
			else { r = .recentWork }
			try descend(tempFD, name, region: r)
		}
		if !ok { incomplete(.recentWork) }
	}

	private mutating func walkRoots() throws {
		try Task.checkCancellation()
		let d = open(documents.path, Self.flags), a = open(support.path, Self.flags), t = open(temporary.path, Self.flags)
		defer { for fd in [d,a,t] where fd >= 0 { _ = close(fd) } }
		if a >= 0 {
			try cas(a)
			for group in ["FeatherLibraryViews-v1", "FeatherPreviewCatalog-v1", "FeatherOriginalImportIndex-v1", "FeatherOperations",
			              "Feather.sqlite","Feather.sqlite-shm","Feather.sqlite-wal"] {
				try descend(a, group, region: .metadata)
			}
			try descend(a, "FeatherPrivate", region: .credentials)
			try inbox(a)
		} else { incomplete(.metadata); incomplete(.objects); incomplete(.credentials); incomplete(.downloadInbox) }
		if d >= 0 {
			try descend(d, "Unsigned", region: .oldImports); try descend(d, "Signed", region: .oldSigned)
			try descend(d, "Archives", region: .exports)
		} else { incomplete(.oldImports); incomplete(.oldSigned); incomplete(.exports) }
		if t >= 0 { try work(t) } else { incomplete(.recentWork) }
		try Task.checkCancellation()
	}
}

struct VersionSpaceMeasurement: Sendable {
	let logical: UInt64
	let insertedAtCommit: UInt64?
	let storedAtCommit: UInt64?
	init(logical: UInt64, insertedAtCommit: UInt64?, storedAtCommit: UInt64? = nil) {
		self.logical = logical; self.insertedAtCommit = insertedAtCommit; self.storedAtCommit = storedAtCommit
	}
}
struct VersionSpaceTotals: Sendable {
	let logical: UInt64?
	let signedInsertions: UInt64?
	let latestSigning: UInt64?
	let latestStored: UInt64?
	let signedCoverage: Int
	let signedCount: Int?
	init(_ versions: [UUID: VersionSpaceMeasurement], signedNewestFirst: [UUID]?) {
		func sum<S: Sequence>(_ values: S) -> UInt64? where S.Element == UInt64 {
			var n: UInt64 = 0
			for x in values {
				let (v, overflow) = n.addingReportingOverflow(x)
				if overflow { return nil }
				n = v
			}
			return n
		}
		logical = sum(versions.values.map(\.logical))
		signedCount = signedNewestFirst?.count
		latestSigning = signedNewestFirst?.first.flatMap { versions[$0]?.insertedAtCommit }
		latestStored = signedNewestFirst?.first.flatMap { versions[$0]?.storedAtCommit }
		let measured = (signedNewestFirst ?? []).compactMap { versions[$0]?.insertedAtCommit }
		signedCoverage = measured.count
		signedInsertions = signedNewestFirst == nil || (measured.isEmpty && signedCount != 0) ? nil : sum(measured)
	}
}
