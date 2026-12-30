// Read-only, descriptor-relative accounting. No selectable path is accepted by
// any deletion API. Never open a credential, manifest payload, IPA or user file.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum StorageRegion: String, CaseIterable, Sendable {
	case objects, metadata, oldImports, oldSigned, exports, activeWork, recentWork, staleWork, credentials, deviceMaterial, privateOther, unknownLibrary, downloadInbox
}
struct StorageBytes: Sendable {
	var logical: UInt64 = 0
	var allocated: UInt64 = 0
	var paths: UInt64 = 0
	var partial = false
}
enum WorkspacePurpose: String, CaseIterable, Sendable {
    case unpack, signing, archive, transfer, other
    static func classify(_ name:String)->Self {
        if name.hasPrefix("FeatherImport_") {return .unpack}
        if name.hasPrefix("FeatherSigning_") {return .signing}
        if name.hasPrefix("FeatherInstall_") || name.hasPrefix("FeatherSharedIPA_") {return .archive}
        if name.hasPrefix("FeatherDownload_") {return .transfer}
        return .other
    }
}
struct StorageFootprint: Sendable {
    var workByPurpose:[WorkspacePurpose:StorageBytes]=[:]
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
	let leases: Set<String>, staleBefore: Date, sharedBefore:Date
	private var out = StorageFootprint(), hardlinks = Set<Inode>(), visited = 0
	private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

	init(documents: URL, support: URL, temporary: URL, leases: Set<String>, staleBefore: Date, sharedBefore:Date?=nil) {
		self.documents = documents; self.support = support; self.temporary = temporary
		self.leases = leases; self.staleBefore = staleBefore;self.sharedBefore=sharedBefore ?? staleBefore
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

    // Recognize CAS representations by private placement + canonical shard/key shape
    // + immutable regular-file mode. A size scan does not claim to verify the digest.
    // Misplaced/unknown entries never become object payload or eligible cleanup.
    private mutating func objects(_ store:Int32)throws {
        let pool=openat(store,"objects",Self.flags)
        guard pool>=0 else{if errno != ENOENT{incomplete(.objects)};return}
        defer{_=close(pool)}
        func validShard(_ n:String)->Bool{
            let b=Array(n.utf8)
            return b.count==2 && b[0]==48 && ((48...57).contains(b[1]) || (97...102).contains(b[1]))
        }
        var needsUnknownPass=false
        for canonical in [true,false] {
            if !canonical && !needsUnknownPass {break}
            let ok=try Self.children(pool){part in
                try check()
                guard validShard(part) else {
                    needsUnknownPass=true
                    if !canonical{try descend(pool,part,region:.unknownLibrary)};return
                }
                let d=openat(pool,part,Self.flags)
                guard d>=0 else {
                    needsUnknownPass=true
                    if !canonical{try descend(pool,part,region:.unknownLibrary)}
                    if errno != ENOENT{incomplete(.objects)};return
                }
                defer{_=close(d)}
                let done=try Self.children(d){n in
                    try check()
                    var s=stat()
                    guard fstatat(d,n,&s,AT_SYMLINK_NOFOLLOW)==0 else{if errno != ENOENT{incomplete(.objects)};return}
                    let b=n.utf8
                    let good=b.count==64 && b.first==part.utf8.last &&
                        b.allSatisfy{(48...57).contains($0)||(97...102).contains($0)} &&
                        s.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG) && s.st_mode & 0o222==0 && s.st_size>0 && s.st_size<=1<<20
                    if canonical && good {account(s,.objects)}
                    if !good{needsUnknownPass=true}
                    if !canonical && !good {try descend(d,n,region:.unknownLibrary)}
                }
                if !done{incomplete(.objects)}
            }
            if !ok{incomplete(.objects)}
        }
    }
	private mutating func cas(_ supportFD: Int32) throws {
		let c = openat(supportFD, "FeatherBundleSnapshots-v1", Self.flags)
		guard c >= 0 else { if errno != ENOENT { incomplete(.objects); incomplete(.metadata) }; return }
		defer { _ = close(c) }
		// Canonical physical pool only, one path per digest. Never traverse
		// refs, rollback hardlinks, trash or partially published transactions.
		try objects(c)
        // The checkpoint's digest-named links are pins on existing canonical
        // objects, not a second pool. Only its small sealed descriptor adds a file.
        for group in [".resume-v1",".resume-build-v1"] {
            let d=openat(c,group,Self.flags)
            guard d>=0 else {if errno != ENOENT{incomplete(.metadata)};continue}
            defer{_=close(d)}
            var st=stat()
            if fstatat(d,"receipt",&st,AT_SYMLINK_NOFOLLOW)==0,
               st.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),st.st_nlink==1 {
                let bounded=st.st_size>=200 && st.st_size<=200+512*32 && (st.st_size-200)%32==0
                account(st,bounded && st.st_mode & 0o222==0 ? .metadata : .unknownLibrary)
            }
        }
		try descend(c, "hints", region: .metadata)
		let ok = try Self.children(c) { version in
			try check()
			guard let versionID=UUID(uuidString:version), versionID.uuidString.lowercased()==version else { return }
			let v = openat(c, version, Self.flags)
			guard v >= 0 else { if errno != ENOENT { incomplete(.metadata) }; return }
			defer { _ = close(v) }
			let catalog=openat(v,"catalog-v1",Self.flags)
            if catalog>=0 {
                defer{_=close(catalog)}
                let accepted:Set<String>=["head","rows","offsets","buckets","bucket-checks"]
                let done=try Self.children(catalog){n in try descend(catalog,n,region:accepted.contains(n) ? .metadata : .unknownLibrary)}
                if !done{incomplete(.metadata)}
            } else if errno != ENOENT {incomplete(.metadata)}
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
				let ok = try Self.children(tempFD) { name in
			try check()
			guard JobWorkspaceCleaner.owns(name) else { return }
			var s = stat()
			guard fstatat(tempFD, name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return }
			#if canImport(Darwin)
			let cutoff=(name.hasPrefix("FeatherSharedIPA_") ? sharedBefore : staleBefore).timeIntervalSince1970
			let old = Double(s.st_mtimespec.tv_sec) < cutoff && Double(s.st_birthtimespec.tv_sec) < cutoff
			#else
			let cutoff=(name.hasPrefix("FeatherSharedIPA_") ? sharedBefore : staleBefore).timeIntervalSince1970
			let old = Double(s.st_mtim.tv_sec) < cutoff && Double(s.st_ctim.tv_sec) < cutoff
			#endif
			let r: StorageRegion
			if leases.contains(name) { r = .activeWork; out.leasedWorkspaces += 1 }
			else if old { r = .staleWork; out.observedStale += 1 }
			else { r = .recentWork }
			let before=out[r]
            try descend(tempFD,name,region:r)
            let k=WorkspacePurpose.classify(name),after=out[r]
            out.workByPurpose[k,default:StorageBytes()].logical+=after.logical-before.logical
            out.workByPurpose[k,default:StorageBytes()].allocated+=after.allocated-before.allocated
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
			let privateFD=openat(a,"FeatherPrivate",Self.flags)
            if privateFD>=0 {
                defer{_=close(privateFD)}
                let ok=try Self.children(privateFD){n in
                    let region:StorageRegion
                    switch n {
                    case "Certificates","OTAIdentity":region = .credentials
                    case "pairingFile.plist":region = .deviceMaterial
                    default:region = .privateOther
                    }
                    try descend(privateFD,n,region:region)
                }
                if !ok{incomplete(.privateOther)}
            } else if errno != ENOENT {incomplete(.credentials);incomplete(.deviceMaterial);incomplete(.privateOther)}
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
