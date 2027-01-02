// A small, private spool for *completed OS-owned* transfers. Never feed picker/Files URLs to receive().
// Payloads are renamed, not copied. The only durable fields are IDs, counts, dates and whitelisted hints.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
@_silgen_name("renameat2") private func inboxRename(_ a:Int32,_ p:UnsafePointer<CChar>,_ b:Int32,_ q:UnsafePointer<CChar>,_ flags:UInt32)->Int32
#endif

struct InboxSource: Codable, Equatable, Sendable {
	let repositoryKey: String // hash of an existing local repository's persistent object ID, not its URL
	let bundleID: String
	let version: String?
	var valid: Bool {
		func token(_ s:String,_ max:Int)->Bool {
			!s.isEmpty && s.utf8.count <= max && s.utf8.allSatisfy {
				(48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [43,45,46,95].contains($0)
			}
		}
		return InboxIdentity.digest(repositoryKey) && token(bundleID,255) && (version.map { token($0,64) } ?? true)
	}
}

struct InboxIdentity: Codable, Equatable, Sendable {
	let jobID: UUID
	let rowKey: String // a SHA-256 digest; upstream UI identifiers can embed full signed URLs
	let manual: Bool
	let source: InboxSource?
	static func digest(_ s:String)->Bool { s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
	var valid: Bool { Self.digest(rowKey) && (source?.valid ?? true) }
}

struct InboxReceipt: Codable, Equatable, Sendable {
	let version: Int
	let identity: InboxIdentity
	let bytes: Int64
	let received: Date
	// This is a per-attempt library UUID, NOT a filesystem path. Check for an actual committed row
	// before retry. An interrupted uncommitted CAS capture is cleaned by the normal library journal.
	var publication: UUID?
	var generation:Int?
}
struct InboxClaim: Sendable { let receipt: InboxReceipt; let file: URL; let token: UUID }
struct InboxScan { var ready:[InboxReceipt]=[]; var expired:[UUID]=[]; var expiredGenerations:[UUID:Int]=[:] }
enum InboxError: Error, Equatable { case invalid, capacity, unavailable, busy, partialTransfer, conflict, webPageResponse }

struct TransferResponse {
	let status: Int
	let expected: Int64?
	let range: String?
	let encoding: String?
    // A response label alone is never grounds to reject a valid ZIP.
    var declaredHTML:Bool=false
    func validate(fileSize: Int64) throws {
		guard fileSize >= 22 else { throw InboxError.partialTransfer }
		if status == 206 {
			// The daemon may have assembled a resumed range with an existing prefix. The file we
			// own must be the entire representation ending at the declared final byte.
			guard let range, range.hasPrefix("bytes "), range.utf8.count <= 96 else { throw InboxError.partialTransfer }
			let p = range.dropFirst(6).split(separator:"/",omittingEmptySubsequences:false)
			let endPoints = p.first?.split(separator:"-",omittingEmptySubsequences:false)
			func digits(_ s:Substring)->Bool { !s.isEmpty && s.utf8.allSatisfy { (48...57).contains($0) } }
			guard p.count == 2, let ends = endPoints, ends.count == 2, let start = Int64(ends[0]),
				let end = Int64(ends[1]), let total = Int64(p[1]), ends.allSatisfy(digits), digits(p[1]), start >= 0, end >= start,
				total == fileSize, end == total - 1, expected == nil || expected == -1 || expected == end-start+1, encoding == nil || encoding?.lowercased() == "identity" else { throw InboxError.partialTransfer }
		} else {
			guard status == 200, range == nil else { throw InboxError.partialTransfer }
			if encoding == nil || encoding?.lowercased() == "identity", let expected, expected >= 0, expected != fileSize {
				throw InboxError.partialTransfer
			}
		}
	}
}

extension TransferResponse {
	init(http:HTTPURLResponse) {
		self.init(status:http.statusCode, expected:http.expectedContentLength >= 0 ? http.expectedContentLength : nil,
			range:http.value(forHTTPHeaderField:"Content-Range"),encoding:http.value(forHTTPHeaderField:"Content-Encoding"),
                  declaredHTML:["text/html","application/xhtml+xml"].contains(http.mimeType?.lowercased() ?? ""))
	}
}

final class DownloadInbox: @unchecked Sendable {
	struct Limits {
		var maxEntries = 8
		var maxFileBytes: Int64 = 128 << 30
		var totalBytes: Int64 = 192 << 30
		var ttl: TimeInterval = 48*3600
	}
	static let shared = DownloadInbox(root: FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
		.appendingPathComponent("FeatherDownloadInbox-v1",isDirectory:true))
	private let root: URL, limits: Limits, lock = NSLock(), fm = FileManager.default
	private var leases: [UUID:UUID] = [:]
	init(root:URL,limits:Limits = Limits()) { self.root = root; self.limits = limits }
	private func locked<T>(_ body:() throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }
	private func slot(_ id:UUID)->URL { root.appendingPathComponent(id.uuidString,isDirectory:true) }
	private func stage(_ id:UUID)->URL { root.appendingPathComponent(".incoming-" + id.uuidString,isDirectory:true) }
	private func payload(_ dir:URL)->URL { dir.appendingPathComponent("archive.ipa") }
	private func meta(_ dir:URL)->URL { dir.appendingPathComponent("receipt.json") }
	private func info(_ u:URL) throws -> stat? {
		var s = stat()
		if lstat(u.path,&s) != 0 { if errno == ENOENT { return nil }; throw InboxError.unavailable }
		return s
	}
	private func isDir(_ u:URL)throws->Bool {
		guard let s = try info(u) else { return false }
		guard s.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw InboxError.invalid }
		return true
	}
	private func syncDir(_ u:URL)throws {
		let fd = open(u.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
		guard fd >= 0 else { throw InboxError.unavailable }; defer { _ = close(fd) }
		guard fsync(fd) == 0 else { throw InboxError.unavailable }
	}
	private func protect(_ u:URL,directory:Bool)throws {
		#if os(iOS)
		#if !targetEnvironment(macCatalyst)
		try fm.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:u.path)
		#endif
		if directory {
			var url=u,v=URLResourceValues(); v.isExcludedFromBackup=true; try url.setResourceValues(v)
		}
		#endif
	}
	private func prepare() throws {
		let parent=root.deletingLastPathComponent()
		try fm.createDirectory(at:parent,withIntermediateDirectories:true)
		guard try isDir(parent) else { throw InboxError.invalid }
		if mkdir(root.path,0o700) != 0 && errno != EEXIST { throw InboxError.unavailable }
		guard try isDir(root) else { throw InboxError.invalid }
		try protect(root,directory:true)
		try syncDir(parent)
	}
	private func exclusive(_ source:URL, _ dest:URL) throws {
		#if canImport(Darwin)
		let rc = renamex_np(source.path,dest.path,UInt32(RENAME_EXCL))
		#else
		let rc = source.path.withCString { a in dest.path.withCString { b in inboxRename(AT_FDCWD,a,AT_FDCWD,b,1) } }
		#endif
		guard rc == 0 else { throw InboxError.unavailable }
	}
	private static func hasHTMLStart(_ fd:Int32)->Bool {
        // Look at a small prefix only after the original ZIP signature gate failed.
        // Neither the prefix nor any server-supplied MIME/URL/text is recorded.
        var bytes=[UInt8](repeating:0,count:256)
        let readCount=bytes.withUnsafeMutableBytes { pread(fd,$0.baseAddress,$0.count,0) }
        guard readCount>0 else{return false}
        let prefix=bytes.prefix(readCount)
        var b=prefix.starts(with:[0xEF,0xBB,0xBF]) ? prefix.dropFirst(3):prefix
        while let x=b.first,[9,10,12,13,32].contains(x) { b=b.dropFirst() }
        let lower=b.map { (65...90).contains($0) ? $0+32:$0 }
        return ["<!doctype html","<html"].contains { word in
            let key=Array(word.utf8)
            return lower.count>key.count && lower.starts(with:key) && [9,10,12,13,32,62].contains(lower[key.count])
        }
    }
    private func checkedFile(_ u:URL,flush:Bool = false,receivedAs response:TransferResponse? = nil) throws -> Int64 {
		let fd = open(u.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
		guard fd >= 0 else { throw InboxError.unavailable }; defer { _ = close(fd) }
		var st = stat(), signature = [UInt8](repeating:0,count:4)
		guard fstat(fd,&st) == 0, st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), st.st_nlink == 1,
			st.st_size >= 22, st.st_size <= limits.maxFileBytes else { throw InboxError.invalid }
        if let response { try response.validate(fileSize:Int64(st.st_size)) }
        guard read(fd,&signature,4)==4 else{ throw InboxError.invalid }
        if signature != [0x50,0x4b,0x03,0x04] {
            if response?.declaredHTML==true && Self.hasHTMLStart(fd) { throw InboxError.webPageResponse }
            throw InboxError.invalid
        }
		if flush {
			guard fchmod(fd,0o600) == 0 else { throw InboxError.unavailable }
			try protect(u,directory:false)
			guard fsync(fd) == 0 else { throw InboxError.unavailable }
		}
		return Int64(st.st_size)
	}
	private func receipt(_ d:URL,id:UUID) throws -> InboxReceipt {
		guard try isDir(d) else { throw InboxError.invalid }
		let fd = open(meta(d).path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
		guard fd >= 0 else { throw InboxError.unavailable }
		let h = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
		var st=stat()
		guard fstat(fd,&st) == 0,st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),st.st_nlink == 1,st.st_size>0,st.st_size<=4096,
			let data = try h.read(upToCount:4097),data.count==Int(st.st_size) else { throw InboxError.invalid }
		let r = try JSONDecoder().decode(InboxReceipt.self,from:data)
		guard r.version==1,(0...3).contains(r.generation ?? 0),r.identity.valid,r.identity.jobID==id,r.bytes>=22,r.bytes<=limits.maxFileBytes else { throw InboxError.invalid }
		return r
	}
	private func write(_ r:InboxReceipt,to d:URL) throws {
		let data=try JSONEncoder().encode(r), temp=d.appendingPathComponent(".meta-" + UUID().uuidString)
		let fd=open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
		guard fd>=0 else { throw InboxError.unavailable }
		defer { try? fm.removeItem(at:temp) }
		let h=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
		try protect(temp,directory:false); try h.write(contentsOf:data); try h.synchronize(); try h.close()
		guard rename(temp.path,meta(d).path)==0 else { throw InboxError.unavailable }
		try syncDir(d)
	}
	private func elements() throws -> [(UUID,URL,Bool)] {
		try fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).compactMap { d in
			let name=d.lastPathComponent, partial=name.hasPrefix(".incoming-")
			let uuid=partial ? String(name.dropFirst(10)) : name
			guard let id=UUID(uuidString:uuid), id.uuidString==uuid else { return nil }
			return (id,d,partial)
		}
	}
	private func remove(_ d:URL)throws {
		guard try isDir(d) else { return }; try fm.removeItem(at:d); try syncDir(root)
	}
	private func enumerate(now:Date) throws -> InboxScan {
		var list=InboxScan()
		for (id,d,isStage) in try elements() {
			// Leased native I/O may continue until the caller actually returns.
			guard leases[id]==nil, (try? isDir(d))==true else { continue }
			if try info(d.appendingPathComponent("cancelled")) != nil { try remove(d); continue }
			guard let r=try? receipt(d,id:id) else {
				// Never erase inaccessible/protected data merely because a read failed.
				// Only an identified pre-receipt draft with neither file is eligible. A quota
				// failure is safer than deleting an unreadable/newer committed format.
				if isStage, try info(meta(d)) == nil, try info(payload(d)) == nil,
				   let time=try? d.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
					now.timeIntervalSince(time)>limits.ttl { try remove(d); list.expired.append(id) }
				continue
			}
			// receive() persists the receipt before taking ownership of URLSession's
			// temporary file. If the process died between those operations, no bytes
			// belong to this draft. Keeping the placeholder blocks same-job redelivery
			// (EEXIST); eight such placeholders would also exhaust the inbox quota.
			// All inbox mutations are serialized. Reclaim ONLY a recognized, unpublished
			// receipt with no payload and no other entries. A protected/error result is
			// never evidence of absence, and a final slot is never treated as a draft.
			if isStage, r.publication == nil, try info(payload(d)) == nil,
			   try fm.contentsOfDirectory(atPath:d.path) == ["receipt.json"] {
				// Never recursively delete an unknown item, even if one appears after
				// enumeration. A receipt-only draft is not a completed/expired job.
				guard unlink(meta(d).path) == 0, rmdir(d.path) == 0 else {throw InboxError.unavailable}
				try syncDir(root)
				continue
			}
			if now.timeIntervalSince(r.received)>limits.ttl {
				try remove(d);list.expired.append(id);list.expiredGenerations[id]=r.generation ?? 0;continue
			}
			guard (try? checkedFile(payload(d))) == r.bytes else { continue }
			if isStage {
				guard try info(slot(id)) == nil else { continue }
				// Crash after take-ownership but before publishing. Re-establish durability, no network fetch.
				_ = try checkedFile(payload(d),flush:true); try syncDir(d); try exclusive(d,slot(id)); try syncDir(root)
			}
			list.ready.append(r)
		}
		return list
	}
	func scan(now:Date=Date()) throws -> InboxScan { try locked { try prepare(); return try enumerate(now:now) } }

	/// Call *only* from didFinishDownloadingTo for an OS-provided temporary URL; synchronous on the
	/// session's serial utility delegate queue. No extraction or CAS work delays URLSession completion.
	func receive(systemFile src:URL,identity:InboxIdentity,response:TransferResponse,now:Date=Date(),generation:Int=0,
		expired:([UUID:Int])->Void = { _ in }) throws -> InboxReceipt {
		try locked {
			guard (0...3).contains(generation),identity.valid,src.isFileURL else { throw InboxError.invalid }
			try prepare()
			let scan=try enumerate(now:now)
			if !scan.expiredGenerations.isEmpty {expired(scan.expiredGenerations)}
			let dest=slot(identity.jobID), draft=stage(identity.jobID)
			if try info(dest) != nil {
				let existing=try receipt(dest,id:identity.jobID)
				guard existing.identity==identity,try info(dest.appendingPathComponent("cancelled"))==nil,
					try checkedFile(payload(dest))==existing.bytes else { throw InboxError.conflict }
				if (existing.generation ?? 0)==generation {return existing}
				// A locked journal may have allowed an older delivery into the spool. Only a newer
				// authorized generation with a complete replacement can displace that unleased copy.
				guard (existing.generation ?? 0)<generation,leases[identity.jobID]==nil else {throw InboxError.conflict}
				_ = try checkedFile(src,receivedAs:response);try remove(dest)
			}
			let size=try checkedFile(src,receivedAs:response)
			let entries=try elements()
			var used:Int64=0
			for (_,d,_) in entries {
				guard try isDir(d) else { throw InboxError.invalid }
				if let st=try info(payload(d)), st.st_size>0 {
					guard Int64(st.st_size)<=limits.totalBytes-used else { throw InboxError.capacity }
					used += Int64(st.st_size)
				}
			}
			guard entries.count<limits.maxEntries,size<=limits.totalBytes-used else { throw InboxError.capacity }
			guard mkdir(draft.path,0o700)==0 else { throw InboxError.unavailable }
			var tookFile=false
			do {
				try protect(draft,directory:true)
				let r=InboxReceipt(version:1,identity:identity,bytes:size,received:now,publication:nil,generation:generation==0 ? nil:generation)
				try write(r,to:draft); try syncDir(root)
				try exclusive(src,payload(draft)); tookFile=true // EXDEV is an error, never fall back to a multi-GB copy.
				guard try checkedFile(payload(draft),flush:true)==size else { throw InboxError.partialTransfer }
				try syncDir(draft); try exclusive(draft,dest); try syncDir(root)
				return r
			} catch {
				if !tookFile { try? remove(draft) }
				throw error
			}
		}
	}
	func claim(_ expected:InboxReceipt) throws -> InboxClaim {
		try locked {
			let id = expected.identity.jobID
			guard leases[id]==nil else { throw InboxError.busy }
			let d=slot(id); var r=try receipt(d,id:id)
			guard try info(d.appendingPathComponent("cancelled"))==nil, r == expected, try checkedFile(payload(d))==r.bytes else { throw InboxError.invalid }
			r.publication=UUID(); try write(r,to:d)
			let token=UUID(); leases[id]=token
			return InboxClaim(receipt:r,file:payload(d),token:token)
		}
	}
	func release(_ c:InboxClaim,retain:Bool) throws {
		try locked {
			let id=c.receipt.identity.jobID
			guard leases[id]==c.token else { return }
			leases.removeValue(forKey:id)
			let cancelled=try info(slot(id).appendingPathComponent("cancelled")) != nil
			if !retain || cancelled { try remove(slot(id)) }
		}
	}
	/// Mark a leased file non-replayable without unlinking it under the active reader. Even if the
	/// next process has an old job checkpoint, an explicit cancellation tombstone wins.
	func revoke(_ id: UUID) throws {
		try locked {
			try prepare()
			for d in [slot(id),stage(id)] where try isDir(d) {
				if leases[id] == nil { try remove(d); continue }
				let mark=d.appendingPathComponent("cancelled")
				let fd=open(mark.path,O_WRONLY|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0o600)
				guard fd>=0 else { throw InboxError.unavailable }
				let success=fsync(fd)==0; _ = close(fd)
				guard success else { throw InboxError.unavailable }; try syncDir(d)
			}
		}
	}

    /// Delete only the exact receipt whose corresponding published generation
    /// the caller just verified. Never remove a newer delivery or staged slot.
    func acknowledge(_ expected: InboxReceipt) throws {
        try locked {
            let id=expected.identity.jobID, d=slot(id)
            guard expected.publication != nil, leases[id] == nil else { throw InboxError.busy }
            try prepare()
            if try info(d) == nil { return }
            guard try receipt(d,id:id) == expected else { throw InboxError.conflict }
            try remove(d)
        }
    }

	/// Caller supplies an owned job UUID only; never delete a picker or URLSession pathname.
	func discard(_ id:UUID)throws {
		try locked {
			guard leases[id]==nil else { return }
			try prepare(); try remove(slot(id)); try remove(stage(id))
		}
	}
}

/// Main-queue adapter for the two Apple callbacks, which can arrive in either order.
/// Not an import completion barrier. One system handler is acknowledged exactly once per delivery.
struct DownloadEventGate {
	private var pending: [() -> Void] = []
	private var didDrain = false
	mutating func event() { didDrain = false }
	mutating func accept(_ completion: @escaping () -> Void) { pending.append(completion); deliver() }
	mutating func drained() { didDrain = true; deliver() }
	private mutating func deliver() {
		guard didDrain, !pending.isEmpty else { return }
		let callbacks=pending; pending=[]; didDrain=false
		for completion in callbacks { completion() }
	}
}
