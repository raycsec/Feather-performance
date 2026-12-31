// Do not trust a legacy path. Every sandbox-relative directory and file is opened without following links.
// The journal is the namespace: completed group at its UUID, unpublished stage, protected original in recovery.
import Foundation
#if os(iOS) && canImport(IDeviceSwift)
import IDeviceSwift
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
@_silgen_name("renameat2") private func linuxRename(_ a:Int32,_ n:UnsafePointer<CChar>,_ b:Int32,_ m:UnsafePointer<CChar>,_ flags:UInt32)->Int32
#endif
private enum MaterialError: Error { case unsafe, io, conflict }
private func safeName(_ n:String)->Bool { !n.isEmpty && n != "." && n != ".." && !n.contains("/") && !n.utf8.contains(0) }
private func protect(_ url: URL, dir: Bool) throws {
	#if os(iOS)
	#if !targetEnvironment(macCatalyst)
	try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
	#endif
	if dir {
		var url = url, values = URLResourceValues()
		values.isExcludedFromBackup = true; try url.setResourceValues(values)
	}
	#endif
}
private final class MaterialDir {
	let fd: Int32, url: URL
	init(fd: Int32, url: URL) throws {
		guard fd >= 0 else { throw MaterialError.io }; self.fd = fd; self.url = url
	}
	convenience init(_ url: URL) throws { try self.init(fd: open(url.path, O_RDONLY|O_NOFOLLOW|O_DIRECTORY|O_CLOEXEC), url:url) }
	deinit { _ = close(fd) }
	func sync() throws { guard fsync(fd) == 0 else { throw MaterialError.io } }
	func info(_ n: String) throws -> stat? {
		guard safeName(n) else { throw MaterialError.unsafe }
		var st = stat()
		if fstatat(fd,n,&st,AT_SYMLINK_NOFOLLOW) != 0 {
			if errno == ENOENT { return nil }; throw MaterialError.io
		}
		return st
	}
	func dir(_ n: String, create: Bool = false) throws -> MaterialDir {
		guard safeName(n) else { throw MaterialError.unsafe }
		if create, mkdirat(fd,n,0o700) != 0 && errno != EEXIST { throw MaterialError.io }
		let d = try MaterialDir(fd: openat(fd,n,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC), url:url.appendingPathComponent(n))
		if create {
			guard fchmod(d.fd,0o700) == 0 else { throw MaterialError.io }
			try protect(d.url,dir:true)
		}
		return d
	}
	func names() throws -> [String] {
		let copy = openat(fd,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC)
		guard copy >= 0 else { throw MaterialError.io }
		guard let d = fdopendir(copy) else { _ = close(copy); throw MaterialError.io }
		defer { closedir(d) }
		var result: [String] = []
		while true {
			errno = 0
			guard let e = readdir(d) else { guard errno == 0 else { throw MaterialError.io }; break }
			let name = withUnsafePointer(to: &e.pointee.d_name) {
				$0.withMemoryRebound(to:CChar.self,capacity:1) { String(validatingUTF8:$0) }
			}
			guard let name, result.count < 4096 else { throw MaterialError.unsafe }
			if name != "." && name != ".." { result.append(name) }
		}
		return result.sorted()
	}
	static func readRegular(_ fd:Int32, harden: URL? = nil) throws -> Data {
		guard fd >= 0 else { throw MaterialError.io }
		let h = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
		var st = stat()
		guard fstat(fd,&st) == 0, st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
			st.st_nlink == 1, st.st_size >= 0, st.st_size <= 8*1024*1024 else { throw MaterialError.unsafe }
		if let harden { guard fchmod(fd,0o600) == 0 else { throw MaterialError.io }; try protect(harden,dir:false) }
		var bytes = Data()
		while let chunk = try h.read(upToCount:65536), !chunk.isEmpty {
			bytes.append(chunk); guard bytes.count <= Int(st.st_size) else { throw MaterialError.io }
		}
		guard bytes.count == Int(st.st_size), harden == nil || fsync(fd) == 0 else { throw MaterialError.io }
		return bytes
	}
	func read(_ n:String, sync:Bool = false) throws -> Data {
		guard safeName(n) else { throw MaterialError.unsafe }
		return try Self.readRegular(openat(fd,n,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK), harden:sync ? url.appendingPathComponent(n) : nil)
	}
	func write(_ bytes:Data, name:String) throws {
		guard safeName(name) else { throw MaterialError.unsafe }
		let file = openat(fd,name,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW|O_CLOEXEC,0o600)
		guard file >= 0 else { throw MaterialError.io }
		let h = FileHandle(fileDescriptor:file,closeOnDealloc:true)
		try protect(url.appendingPathComponent(name),dir:false)
		try h.write(contentsOf:bytes); try h.synchronize(); try h.close()
	}
	func move(_ n:String, to dest:MaterialDir, as m:String) throws {
		guard safeName(n), safeName(m) else { throw MaterialError.unsafe }
		#if canImport(Darwin)
		let rc = renameatx_np(fd,n,dest.fd,m,UInt32(RENAME_EXCL))
		#else
		let rc = n.withCString { src in m.withCString { dst in linuxRename(fd,src,dest.fd,dst,1) } }
		#endif
		guard rc == 0 else { throw MaterialError.io }
	}
}
private enum Material: Equatable {
	case file(Data), group([String:Data])
	func write(_ dest:MaterialDir, _ name:String) throws {
		switch self {
		case .file(let data): try dest.write(data,name:name)
		case .group(let files):
			let group = try dest.dir(name,create:true)
			for (n,bytes) in files { try group.write(bytes,name:n) }
			try group.sync()
		}
	}
}
private enum Layout {
	case file, certificate, ota
	func read(_ parent:MaterialDir, _ name:String, sync:Bool = false) throws -> Material {
		if self == .file { return .file(try parent.read(name,sync:sync)) }
		let dir = try parent.dir(name), names = try dir.names(), files = names.filter { $0 != ".DS_Store" }
		switch self {
		case .ota: guard Set(files) == ["chain.pem","private-key.pem"] else { throw MaterialError.unsafe }
		case .certificate:
			guard files.count == 2, Set(files.map { ($0 as NSString).pathExtension.lowercased() }) == ["p12","mobileprovision"] else { throw MaterialError.unsafe }
		case .file: break
		}
		var result:[String:Data] = [:]
		for n in names { result[n] = try dir.read(n,sync:sync) }
		if sync {
			guard fchmod(dir.fd,0o700) == 0 else { throw MaterialError.io }
			try protect(dir.url,dir:true); try dir.sync()
		}
		return .group(result)
	}
}

final class PrivateMaterialMigration {
	let documents: URL, support: URL
	private let lock = NSLock()
	private var scanned = false, incomplete = false
	private var retryAfter: TimeInterval = 0
	var issues: Bool { lock.lock(); defer { lock.unlock() }; return incomplete }
	var root: URL { support.appendingPathComponent("FeatherPrivate",isDirectory:true) }
	init(documents:URL,support:URL) { self.documents = documents; self.support = support }
	static func validID(_ id:String) -> Bool { UUID(uuidString:id)?.uuidString.lowercased() == id.lowercased() }

	private func migrate(_ name:String, layout:Layout, from src:MaterialDir?, to dst:MaterialDir, recovery:MaterialDir) throws {
		#if os(iOS)
		if let src, try src.info(name) != nil {
			let file = src.url.appendingPathComponent(name)
			var result:Result<Void,Error>?, error:NSError?
			NSFileCoordinator(filePresenter:nil).coordinate(writingItemAt:file,options:.forMoving,error:&error) { u in
				result = Result {
					guard u.standardizedFileURL.path == file.standardizedFileURL.path else { throw MaterialError.conflict }
					try self.coordinated(name,layout,src,dst,recovery)
				}
			}
			if let error { throw error }
			guard let result else { throw MaterialError.io }; try result.get(); return
		}
		#endif
		try coordinated(name,layout,src,dst,recovery)
	}
	// Publish the group atomically, check exact bytes and sync prior to touching the original.
	// Retire the actual moved entry only after comparing it again under private ownership.
	private func coordinated(_ n:String,_ layout:Layout,_ src:MaterialDir?,_ dst:MaterialDir,_ back:MaterialDir) throws {
		if try back.info(n) != nil {
			guard try dst.info(n) != nil, try layout.read(back,n,sync:true) == layout.read(dst,n,sync:true) else {
				if let src, try src.info(n) == nil { try back.move(n,to:src,as:n); try src.sync(); try back.sync() }
				throw MaterialError.conflict
			}
			try dst.sync(); try FileManager.default.removeItem(at:back.url.appendingPathComponent(n)); try back.sync()
		}
		guard let src, try src.info(n) != nil else { return }
		let value = try layout.read(src,n)
		if try dst.info(n) == nil {
			let stage = ".stage-" + UUID().uuidString
			defer { try? FileManager.default.removeItem(at:dst.url.appendingPathComponent(stage)) }
			try value.write(dst,stage)
			guard try layout.read(dst,stage,sync:true) == value else { throw MaterialError.io }
			try dst.move(stage,to:dst,as:n)
		}
		guard try layout.read(dst,n,sync:true) == value else { throw MaterialError.conflict }
		try dst.sync()
		guard try layout.read(src,n) == value else { throw MaterialError.conflict }
		try src.move(n,to:back,as:n); try back.sync(); try src.sync()
		guard try layout.read(back,n,sync:true) == layout.read(dst,n,sync:true) else { throw MaterialError.conflict }
		try FileManager.default.removeItem(at:back.url.appendingPathComponent(n)); try back.sync()
	}

	func prepare() throws {
		lock.lock(); defer { lock.unlock() }
		let now = ProcessInfo.processInfo.systemUptime
		// Multiple cells can request the same identity during a File Provider conflict. Serve the
		// existing private copy instead of repeatedly traversing public files on every redraw.
		if scanned || (incomplete && now < retryAfter) {
			_ = try MaterialDir(support).dir("FeatherPrivate")
			return
		}
		try FileManager.default.createDirectory(at:support,withIntermediateDirectories:true)
		let s = try MaterialDir(support), base = try s.dir("FeatherPrivate",create:true)
		let certs = try base.dir("Certificates",create:true), quarantine = try base.dir("LegacyUntrusted",create:true)
		let back = try base.dir(".recovery",create:true), backCert = try back.dir("Certificates",create:true)
		try MaterialDir(support.deletingLastPathComponent()).sync()
		try s.sync(); try base.sync(); try back.sync()
		for dir in [base,certs,quarantine] {
			for n in try dir.names() where n.hasPrefix(".stage-") && Self.validID(String(n.dropFirst(7))) {
				try FileManager.default.removeItem(at:dir.url.appendingPathComponent(n))
			}
		}
		let docs = try MaterialDir(documents)
		var problem = false
		func attempt(_ body:() throws -> Void) { do { try body() } catch { problem = true } }
		for n in ["server.pem","server.crt","commonName.txt"] {
			attempt { try migrate(n,layout:.file,from:docs,to:quarantine,recovery:back) }
		}
		attempt { try migrate("pairingFile.plist",layout:.file,from:docs,to:base,recovery:back) }
		attempt { try migrate("OTAIdentity",layout:.ota,from:docs,to:base,recovery:back) }
		attempt {
			let old = try docs.info("Certificates") == nil ? nil : docs.dir("Certificates")
			for id in try Set((old?.names() ?? []) + backCert.names()) where Self.validID(id) {
				attempt { try migrate(id,layout:.certificate,from:old,to:certs,recovery:backCert) }
			}
		}
		incomplete = problem; scanned = !problem; retryAfter = now + 5
	}
	func privateDirectory(_ id:String) throws -> URL {
		try prepare(); guard Self.validID(id) else { throw MaterialError.unsafe }
		let d = try MaterialDir(root).dir("Certificates").dir(id)
		for name in try d.names() {
			guard let st = try d.info(name), st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), st.st_nlink == 1 else { throw MaterialError.unsafe }
		}
		return d.url
	}
	func saveCertificate(_ id:String,key:Data,profile:Data) throws -> URL {
        guard !key.isEmpty,key.count<=8<<20 else {throw CertificateSourceReadError.identity}
        guard !profile.isEmpty,profile.count<=8<<20 else {throw CertificateSourceReadError.profile}
		try prepare(); lock.lock(); defer { lock.unlock() }; guard Self.validID(id) else { throw MaterialError.unsafe }
		let dest = try MaterialDir(root).dir("Certificates"), stage = ".stage-" + UUID().uuidString
		defer { try? FileManager.default.removeItem(at:dest.url.appendingPathComponent(stage)) }
        let files=["identity.p12":key,"profile.mobileprovision":profile]
        try Material.group(files).write(dest,stage)
        // Bind both selected byte strings to the named private members before
        // atomic publication. No persistence, telemetry or logging of hashes.
        guard try Layout.certificate.read(dest,stage) == .group(files) else {throw MaterialError.io}
		try dest.move(stage,to:dest,as:id); try dest.sync(); return dest.url.appendingPathComponent(id)
	}
	func replacePairing(_ bytes:Data, validate:(URL) -> Bool) throws {
		try prepare(); lock.lock(); defer { lock.unlock() }
		let dest = try MaterialDir(root), name = "pairingFile.plist", stage = ".stage-" + UUID().uuidString
		if let st = try dest.info(name) {
			guard st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), st.st_nlink == 1 else { throw MaterialError.unsafe }
		}
		defer { try? FileManager.default.removeItem(at:dest.url.appendingPathComponent(stage)) }
		try dest.write(bytes,name:stage)
		guard try dest.read(stage) == bytes, validate(dest.url.appendingPathComponent(stage)), renameat(dest.fd,stage,dest.fd,name) == 0 else { throw MaterialError.io }
		try dest.sync()
	}
	func pairingPath() throws -> String {
		try prepare(); let d = try MaterialDir(root)
		guard let st = try d.info("pairingFile.plist"), st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), st.st_nlink == 1 else { throw MaterialError.unsafe }
		return d.url.appendingPathComponent("pairingFile.plist").path
	}
	func deleteCertificates(_ id:String) throws {
		try prepare(); lock.lock(); defer { lock.unlock() }
		guard !incomplete, Self.validID(id) else { throw MaterialError.conflict }
		let d = try MaterialDir(root).dir("Certificates")
		if try d.info(id) != nil {
			_ = try d.dir(id); try FileManager.default.removeItem(at:d.url.appendingPathComponent(id))
		}
		try d.sync()
	}
}

// Identify only the selected input that failed a normal read. Do not map
// later private-storage errors (for example, ENOSPC) into "bad password".
enum CertificateSourceReadError:Error {
    case identity, profile
    static func readPair(key:()throws->Data,profile:()throws->Data)throws -> (key:Data,profile:Data) {
        let a:Data,b:Data
        do {a=try key()} catch is CancellationError {throw CancellationError()} catch {throw Self.identity}
        do {b=try profile()} catch is CancellationError {throw CancellationError()} catch {throw Self.profile}
        return (a,b)
    }
}

enum PrivateMaterialStore {
	private static let migration = PrivateMaterialMigration(documents: FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0],
		support: FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0])
	static var root: URL { migration.root }
	static func prepare() throws {
		do { try migration.prepare(); UserDefaults.standard.set(migration.issues,forKey:"Feather.privateMigrationNeedsReview") }
		catch { UserDefaults.standard.set(true,forKey:"Feather.privateMigrationNeedsReview"); throw error }
	}
	static func certificateDirectory(_ id:String) throws -> URL { try migration.privateDirectory(id) }
	static func deleteCertificates(_ id:String) throws { try migration.deleteCertificates(id) }
	static func pairingPath() -> String? { try? migration.pairingPath() }
	#if os(iOS)
	static func selectedData(_ source:URL) throws -> Data {
		guard source.isFileURL else { throw MaterialError.unsafe }
		let scoped = source.startAccessingSecurityScopedResource()
		defer { if scoped { source.stopAccessingSecurityScopedResource() } }
		var result:Result<Data,Error>?, error:NSError?
		NSFileCoordinator(filePresenter:nil).coordinate(readingItemAt:source,options:.withoutChanges,error:&error) { url in
			result = Result { try MaterialDir.readRegular(open(url.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)) }
		}
		if let error { throw error }
		guard let result else { throw MaterialError.io }; return try result.get()
	}
	static func saveCertificate(_ id:String,key:URL,profile:URL) throws -> URL {
		let pair=try CertificateSourceReadError.readPair(key:{try selectedData(key)},profile:{try selectedData(profile)})
        return try migration.saveCertificate(id,key:pair.key,profile:pair.profile)
	}
    // Standalone storage consumers need not link the unrelated device-pairing
    // framework. The shipping app still requires and compiles it: no permissive stub.
    #if canImport(IDeviceSwift)
	static func importPairing(_ source:URL) throws {
		let bytes = try selectedData(source)
		try migration.replacePairing(bytes) { HeartbeatManager.validatesPairingFile(at: $0.path) }
	}
    #endif
	#endif
}
