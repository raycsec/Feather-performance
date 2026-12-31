// UI metadata only. The immutable source version, NOT this projection, is the
// input to signing/export/installation. No user executable is staged or run.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
@_silgen_name("renameat2")
private func projectionRename(_ a: Int32, _ source: UnsafePointer<CChar>, _ b: Int32, _ target: UnsafePointer<CChar>, _ flags: UInt32) -> Int32
#endif

enum SnapshotProjectionError: LocalizedError {
	case requiresInspection, invalidPackage
	var errorDescription: String? {
		switch self {
		case .requiresInspection: return "This executable requires the standard import inspection."
		case .invalidPackage: return "The snapshot does not contain a readable application bundle."
		}
	}
}

enum SnapshotProjection {
	typealias Cancel = @Sendable () -> Bool
    /// Read the canonical generation's hashed Info.plist, never trust a present-looking directory.
    static func verifyPublishedInfo(store: URL, id: UUID, generation: String, projection: URL,
                                    cancelled: @escaping Cancel) async throws -> String {
        try await Task.detached(priority:.utility) {
            let lookup=Lookup(store,id,generation,cancelled)
            guard let row=try lookup.stat("Info.plist"),row.kind==70,row.size>0,row.size<=infoLimit
            else { throw SnapshotProjectionError.invalidPackage }
            let bytes=try lookup.read("Info.plist",size:Int(row.size))
            try InboxProjectionWitness.matches(projection,sealedInfo:bytes)
            try lookup.ensureRunning()
            guard let plist=try PropertyListSerialization.propertyList(from:bytes,format:nil) as? [String:Any],
                  let bid=plist["CFBundleIdentifier"] as? String,!bid.isEmpty else { throw SnapshotProjectionError.invalidPackage }
            return bid
        }.value
    }

	private static let infoLimit = 4 << 20
	private static let iconLimit = 2 << 20

	// The following readers are used only on the one detached operation thread.
	private final class Lookup {
		let root: String, id: String, generation: String, cancelled: Cancel
		init(_ root: URL, _ id: UUID, _ generation: String, _ cancelled: @escaping Cancel) {
			self.root = root.path; self.id = id.uuidString.lowercased()
			self.generation = generation; self.cancelled = cancelled
		}
		var stop: Bool { Task.isCancelled || cancelled() }
		var pointer: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
		static let check: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { raw in
			guard let raw else { return 1 }
			return Unmanaged<Lookup>.fromOpaque(raw).takeUnretainedValue().stop ? 1 : 0
		}
		func ensureRunning() throws { if stop { throw CancellationError() } }
		func checked(_ status: Int32) throws {
			if status == ECANCELED { throw CancellationError() }
			if status != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(status)) }
		}
		func stat(_ path: String) throws -> (kind: Int32, size: UInt64)? {
			try ensureRunning()
			var kind: Int32 = 0, size: UInt64 = 0
			let rc = fs_snapshot_member_stat(root, id, generation, path, &kind, &size, Self.check, pointer)
			if rc == ENOENT { return nil }
			try checked(rc); return (kind, size)
		}
		// Each read starts with an empty private buffer. Never expose the
		// provisional bytes unless the complete canonical member hash passed.
		var data = Data(), max = 0
		func read(_ path: String, size: Int) throws -> Data {
			data = Data(); max = size
			defer { data = Data() }
			let rc = fs_snapshot_read_generation(root, id, generation, path, UInt64(size), { raw, ptr, n in
				guard let raw, let ptr else { return EINVAL }
				let x = Unmanaged<Lookup>.fromOpaque(raw).takeUnretainedValue()
				guard n <= x.max - x.data.count else { return EFBIG }
				x.data.append(ptr.assumingMemoryBound(to: UInt8.self), count: n); return 0
			}, Self.check, pointer)
			try checked(rc)
			guard data.count == size else { throw SnapshotProjectionError.invalidPackage }
			return data
		}

		var executable = "", rangeError: Int32 = 0
		func inspect(_ name: String, size: UInt64) throws -> Bool {
			executable = name; rangeError = 0
			let outcome = fp_probe_signature(size, { raw, at, out, count in
				guard let raw, let out else { return EINVAL }
				let x = Unmanaged<Lookup>.fromOpaque(raw).takeUnretainedValue()
				let rc = fs_snapshot_read_range(x.root, x.id, x.generation, x.executable,
					at, out, count, Lookup.check, raw)
				if rc != 0 { x.rangeError = rc }
				return rc
			}, pointer)
			try checked(rangeError) // damaged source / cancellation is NOT a compatibility fallback
			switch outcome {
			case Int32(FP_SIG_CANDIDATE): return true
			case Int32(FP_SIG_NOT_CANDIDATE): return false
			default: throw SnapshotProjectionError.requiresInspection
			}
		}
	}

	private static func component(_ name: String) -> Bool {
		!name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
			!name.utf8.contains { $0 < 32 || $0 == 47 || $0 == 92 || $0 == 58 }
	}
	private static func iconNames(_ plist: [String: Any]) -> [String] {
		var stem: String?
		for key in ["CFBundleIcons","CFBundleIcons~ipad"] {
			if let icons = plist[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
			   let list = primary["CFBundleIconFiles"] as? [String], let value = list.last { stem = value; break }
		}
		if stem == nil { stem = (plist["CFBundleIconFiles"] as? [String])?.last }
		// Match LibraryAppMetadata/PublicPreviewCache. No asset catalogs,
		// unconsumed aliases or alternate icon sets are part of the projection.
		guard let name = stem ?? plist["CFBundleIconFile"] as? String, component(name), name.utf8.count <= 180
		else { return [] }
		let base = name.lowercased().hasSuffix(".png") ? String(name.dropLast(4)) : name
		guard !base.isEmpty else { return [] }
		return [".png","@2x.png","@3x.png","@2x~ipad.png","~ipad.png"].map { base+$0 }
	}
	private static func plausibleIcon(_ data: Data) -> Bool {
		// A PNG copied only for the UI must also have bounded decoded dimensions.
		// Some Xcode-optimized PNGs carry a small CgBI chunk before IHDR.
		guard data.count >= 33, data.starts(with: [137,80,78,71,13,10,26,10]) else { return false }
		func word(_ i: Int) -> Int {
			(Int(data[i]) << 24) | (Int(data[i+1]) << 16) | (Int(data[i+2]) << 8) | Int(data[i+3])
		}
		var i = 8
		if word(i+4) == 0x43674249 { let n = word(i); guard n <= 1024 else { return false }; i += 12+n }
		guard i <= data.count-25, word(i) == 13, word(i+4) == 0x49484452 else { return false }
		return (1...1024).contains(word(i+8)) && (1...1024).contains(word(i+12))
	}

	static func publish(store: URL, id: UUID, appName: String, generation: String, target: URL,
		markerName: String, cancelled: @escaping Cancel) async throws -> URL {
		guard store.isFileURL, target.isFileURL, component(appName), appName.lowercased().hasSuffix(".app"),
		      appName.count > 4, component(markerName), generation.utf8.count == 64,
		      generation.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
			throw SnapshotProjectionError.invalidPackage
		}
		let task = Task.detached(priority: .utility) {
			let lookup = Lookup(store, id, generation, cancelled)
			let fm = FileManager.default
			try lookup.ensureRunning()
			guard let info = try lookup.stat("Info.plist"), info.kind == 70, info.size > 0, info.size <= infoLimit else {
				throw SnapshotProjectionError.invalidPackage
			}
			let data = try lookup.read("Info.plist", size: Int(info.size))
			guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
			      let identifier = plist["CFBundleIdentifier"] as? String, !identifier.isEmpty,
			      let exe = plist["CFBundleExecutable"] as? String, component(exe),
			      let member = try lookup.stat(exe), member.kind == 70, member.size > 0 else {
				throw SnapshotProjectionError.invalidPackage
			}
			let structure = try lookup.inspect(exe, size: member.size)
			let profile = try lookup.stat("embedded.mobileprovision"), resources = try lookup.stat("_CodeSignature/CodeResources")
			let hint = structure && profile?.kind == 70 && (profile?.size ?? 0) > 0 &&
				resources?.kind == 70 && (resources?.size ?? 0) > 0
			let parent = target.deletingLastPathComponent()
			let draft = parent.appendingPathComponent(".metadata-" + UUID().uuidString, isDirectory: true)
			try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
			try fm.createDirectory(at: draft, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
			defer { try? fm.removeItem(at: draft) }
			let display = draft.appendingPathComponent(appName, isDirectory: true)
			try fm.createDirectory(at: display, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
			try data.write(to: display.appendingPathComponent("Info.plist"), options: .withoutOverwriting)
			var remaining = iconLimit
			for icon in iconNames(plist) where icon != exe {
				guard let row = try lookup.stat(icon), row.kind == 70, row.size > 0, row.size <= remaining else { continue }
				let png = try lookup.read(icon, size: Int(row.size))
				remaining -= png.count // bound bytes fetched, even for unusable artwork
				guard plausibleIcon(png) else { continue }
				try png.write(to: display.appendingPathComponent(icon), options: .withoutOverwriting)
				break // preview UI consumes only its first usable artwork
			}
			if hint { try Data([1]).write(to: draft.appendingPathComponent(markerName), options: .withoutOverwriting) }
			// Derive presentation detail from the same verified lookup and probe.
			// No second parser or expensive re-read; no negative value becomes a positive marker.
			else {
				let evidence: LibrarySignatureEvidence
				if profile == nil { evidence = .missingProfile }
				else if !structure { evidence = .notCandidate }
				else { evidence = .incompleteMetadata }
				try evidence.writeNegative(to: draft)
			}
			guard let final = try lookup.stat("Info.plist"), final.kind == 70, final.size == info.size else {
				throw SnapshotProjectionError.invalidPackage
			}
			try lookup.ensureRunning()
			#if canImport(Darwin)
			let rc = renamex_np(draft.path, target.path, UInt32(RENAME_EXCL))
			#else
			let rc = draft.path.withCString { src in target.path.withCString { dst in
				projectionRename(AT_FDCWD, src, AT_FDCWD, dst, 1)
			} }
			#endif
			guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
			return target.appendingPathComponent(appName, isDirectory: true)
		}
		return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
	}
}
