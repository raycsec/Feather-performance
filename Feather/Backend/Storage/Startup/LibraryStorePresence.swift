// Tiny private marker records only that the expected SQLite location has existed.
// It contains no rows, file paths or credentials. Never rewrite or remove database files.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct LibraryStorePresence: Sendable {
	let sqlite: URL
	let legacyRoots: [URL]
	private var marker: URL { sqlite.deletingLastPathComponent().appendingPathComponent(".FeatherLibraryPresent-v1") }

	private func node(_ url: URL) throws -> stat? {
		var info = stat()
		if lstat(url.path, &info) == 0 { return info }
		if errno == ENOENT { return nil }
		throw LibraryOpenProblem(.unavailable, code:Int(errno))
	}

	private func previouslyMarked() throws -> Bool {
		guard let mark = try node(marker) else { return false }
		// Even a malformed marker is NOT permission to create a new library.
		guard mark.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), mark.st_nlink == 1 else {
			throw LibraryOpenProblem(.invalid)
		}
		return true
	}

	/// Pin the Core Data store UUID separately from the row data. Existing
	/// installations acquire the pin on their first verified open. An empty
	/// marker is a durable legacy-presence anchor, never permission to replace.
	func pinnedIdentity() throws -> UUID? {
		guard try previouslyMarked() else { return nil }
		let flags = O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK
		#if canImport(Darwin)
		let fd = Darwin.open(marker.path, flags)
		#else
		let fd = Glibc.open(marker.path, flags)
		#endif
		guard fd >= 0 else { throw LibraryOpenProblem(.unavailable,code:Int(errno)) }
		defer { _ = close(fd) }
		var file = stat()
		guard fstat(fd,&file) == 0, file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), file.st_nlink == 1,
			file.st_size == 0 || file.st_size == 36 else { throw LibraryOpenProblem(.invalid) }
		if file.st_size == 0 { return nil }
		var bytes = [UInt8](repeating:0,count:36)
		let count = bytes.withUnsafeMutableBytes { read(fd,$0.baseAddress,36) }
		guard count == 36, let id = UUID(uuidString:String(decoding:bytes,as:UTF8.self)) else { throw LibraryOpenProblem(.invalid) }
		return id
	}

	func confirm(identity: UUID) throws {
		if let prior = try pinnedIdentity() {
			guard prior == identity else { throw LibraryOpenProblem(.identity) }; return
		}
		try remember()
		// Atomic replacement here affects *only our own marker*, never sqlite/WAL/SHM.
		try Data(identity.uuidString.utf8).write(to:marker,options:.atomic)
		let fd = try openMarkerForSync()
		defer { _ = close(fd) }
		guard fsync(fd) == 0, try pinnedIdentity() == identity else { throw LibraryOpenProblem(.unavailable,code:Int(errno)) }
		try syncParent()
	}
	private func openMarkerForSync() throws -> Int32 {
		#if canImport(Darwin)
		let fd = Darwin.open(marker.path, O_RDWR|O_CLOEXEC|O_NOFOLLOW)
		#else
		let fd = Glibc.open(marker.path, O_RDWR|O_CLOEXEC|O_NOFOLLOW)
		#endif
		guard fd >= 0 else { throw LibraryOpenProblem(.unavailable,code:Int(errno)) }; return fd
	}
	private func syncParent() throws {
		#if canImport(Darwin)
		let fd = Darwin.open(marker.deletingLastPathComponent().path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
		#else
		let fd = Glibc.open(marker.deletingLastPathComponent().path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
		#endif
		guard fd >= 0 else { throw LibraryOpenProblem(.unavailable,code:Int(errno)) }
		defer { _ = close(fd) }
		guard fsync(fd) == 0 else { throw LibraryOpenProblem(.unavailable,code:Int(errno)) }
	}

	/// Recheck the pathname after mounting too: an open descriptor by itself
	/// is not a valid user library if its named database was removed.
	func requireExistingFile() throws {
		guard let file = try node(sqlite) else { throw LibraryOpenProblem(.missing) }
		guard file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), file.st_nlink == 1, file.st_size > 0 else {
			throw LibraryOpenProblem(.invalid)
		}
	}

	/// Called off the UI queue, before Core Data is allowed to create or open anything.
	/// Only inspect directory entries (not their contents) if the SQLite file is absent.
	func preflight() throws {
		let marked = try previouslyMarked()
		if let file = try node(sqlite) {
			guard file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), file.st_nlink == 1, file.st_size > 0 else {
				throw LibraryOpenProblem(.invalid)
			}
			// Legacy installations gain the presence guard *before* a potentially failing open.
			if !marked { try remember() }
			return
		}
		if marked { throw LibraryOpenProblem(.missing) }
		for suffix in ["-wal","-shm","-journal"] {
			if try node(URL(fileURLWithPath:sqlite.path+suffix)) != nil { throw LibraryOpenProblem(.missing) }
		}
		for url in legacyRoots {
			guard let info = try node(url) else { continue }
			guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw LibraryOpenProblem(.missing) }
			let flags = O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC
			#if canImport(Darwin)
			let fd = Darwin.open(url.path, flags)
			#else
			let fd = Glibc.open(url.path, flags)
			#endif
			guard fd >= 0 else { throw LibraryOpenProblem(.unavailable, code:Int(errno)) }
			guard let dir = fdopendir(fd) else { let e = errno; _ = close(fd); throw LibraryOpenProblem(.unavailable, code:Int(e)) }
			defer { closedir(dir) }
			while true {
				errno = 0
				guard let entry = readdir(dir) else {
					if errno != 0 { throw LibraryOpenProblem(.unavailable, code:Int(errno)) }
					break
				}
				let isDot = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
					ptr.withMemoryRebound(to:CChar.self, capacity:1) { strcmp($0,".") == 0 || strcmp($0,"..") == 0 }
				}
				if !isDot { throw LibraryOpenProblem(.missing) }
			}
		}
		// No marker, sidecars or existing library payload. Only a genuine first
		// install may ask Core Data to create at its unchanged default location.
	}

	func remember() throws {
		if try previouslyMarked() { return }
		let flags = O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC
		#if canImport(Darwin)
		let fd = Darwin.open(marker.path, flags, 0o600)
		#else
		let fd = Glibc.open(marker.path, flags, 0o600)
		#endif
		if fd < 0 {
			let code = errno
			if code == EEXIST, try previouslyMarked() { return }
			throw LibraryOpenProblem(code == ENOSPC ? .full : .unavailable, code:Int(code))
		}
		// Presence itself is the marker. No source data is copied or modified.
		defer { _ = close(fd) }
		guard fsync(fd) == 0 else { throw LibraryOpenProblem(.unavailable, code:Int(errno)) }
		try syncParent()
	}
}
