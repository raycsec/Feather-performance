import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum DiagnosticError: Error { case inaccessible, corrupt, invalidLimit, outputConflict }

/// Single-owner disk engine. Immutable, bounded JSONL segments, with a bounded
/// mutable tail in memory. Publish by replacing ONE segment with a same-directory
/// fsync'd temp file. A process crash leaves either complete old or new records.
/// Quota reserves two whole segments for replacement and directory overhead.
final class DiagnosticRing {
	static let segmentBytes = 64 * 1024
	static let choices: [Int64] = [1, 5, 10, 25, 50, 100].map { Int64($0) * 1_000_000 }
	let root: URL
	private(set) var limit: Int64
	private let fm = FileManager.default
	private var ready = false
	private var numbers: [Int64] = []
	private var tail = Data()
	private var exportEpoch = UUID()
	private let enc = JSONEncoder()
	private let dec = JSONDecoder()

    // Negative hints only, scoped to the exact private file generation inspected.
    // A false positive costs a segment read; a changed/unknown file always falls
    // back to decoding it. No new diagnostic details or indexes are persisted.
    private struct Bloom {
        var a: UInt64 = 0, b: UInt64 = 0
        mutating func insert(_ id: UUID) {
            let h = UInt(bitPattern: id.hashValue)
            a |= UInt64(1) << (h & 63); b |= UInt64(1) << ((h >> 6) & 63)
        }
        func mayContain(_ id: UUID) -> Bool {
            let h = UInt(bitPattern: id.hashValue)
            return a & (UInt64(1) << (h & 63)) != 0 && b & (UInt64(1) << ((h >> 6) & 63)) != 0
        }
    }
    private struct Facts {
        var all = Bloom(), errors = Bloom(), hasError = false
        mutating func insert(_ e: DiagnosticEvent, lastJob: inout UUID?, lastError: inout UUID?) {
            let failed = e.isError
            if let job = e.job {
                if job != lastJob { all.insert(job); lastJob = job }
                if failed, job != lastError { errors.insert(job); lastError = job }
            }
            hasError = hasError || failed
        }
        func excludes(_ filter: DiagnosticFilter) -> Bool {
            if filter.errorsOnly && !hasError { return true }
            guard let job = filter.job else { return false }
            return !(filter.errorsOnly ? errors : all).mayContain(job)
        }
    }
    private struct Stamp: Equatable {
        let device, inode: UInt64
        let size, seconds, nanos: Int64
        init(_ s: stat) {
            device = UInt64(truncatingIfNeeded: s.st_dev); inode = UInt64(s.st_ino); size = Int64(s.st_size)
            #if canImport(Darwin)
            seconds = Int64(s.st_ctimespec.tv_sec); nanos = Int64(s.st_ctimespec.tv_nsec)
            #else
            seconds = Int64(s.st_ctim.tv_sec); nanos = Int64(s.st_ctim.tv_nsec)
            #endif
        }
    }
    private var hints: [Int64: (Stamp, Facts)] = [:]
    // A normal "refresh latest 100" should not decode the same recent rows
    // again. This cache is separate from the per-segment negative hints: at most
    // two positive slices of <=125 rows; no exported bytes or persisted index.
    private struct HotKey: Equatable {
        let segment: Int64, stamp: Stamp, length: Int, filter: DiagnosticFilter
        let before: Int?, limit: Int
    }
    private var hot: [(HotKey, [DiagnosticRow])] = []

	init(root: URL, limit: Int64) {
		self.root = root; self.limit = Self.choices.contains(limit) ? limit : 25_000_000
		enc.dateEncodingStrategy = .millisecondsSince1970
		dec.dateDecodingStrategy = .millisecondsSince1970
	}

	private var slots: Int { Int(limit) / Self.segmentBytes - 2 }
	private var pending: URL { root.appendingPathComponent(".pending") }
	private func url(_ n: Int64) -> URL { root.appendingPathComponent(String(format: "%019lld.jsonl", n)) }

	private func metadata(_ path: URL) throws -> stat {
		var s = stat()
		guard lstat(path.path, &s) == 0 else { throw DiagnosticError.inaccessible }
		return s
	}
	private func bytes(_ n: Int64) throws -> Data {
		let u = url(n), s = try metadata(u)
		guard (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), s.st_size >= 0, s.st_size <= Self.segmentBytes else {
			throw DiagnosticError.corrupt
		}
		return try Data(contentsOf: u)
	}

	func open() throws {
		guard !ready else { return }
		try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
		guard (try metadata(root).st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw DiagnosticError.inaccessible }
		#if os(iOS)
		try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
		var dir = root, flags = URLResourceValues(); flags.isExcludedFromBackup = true; try dir.setResourceValues(flags)
		#endif
		numbers = []; hints.removeAll(keepingCapacity: true); hot.removeAll()
		for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
			if item.lastPathComponent == ".pending" {
				guard (try metadata(item).st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw DiagnosticError.corrupt }
				try fm.removeItem(at: item); continue
			}
			let stem = item.deletingPathExtension().lastPathComponent
			guard item.pathExtension == "jsonl", stem.utf8.count == 19, let n = Int64(stem), n >= 0,
				url(n).lastPathComponent == item.lastPathComponent else { throw DiagnosticError.corrupt }
			numbers.append(n)
		}
		numbers.sort()
		try trim(to: slots)
		tail = try numbers.last.map(bytes) ?? Data()
		if !tail.isEmpty && tail.last != 10 { throw DiagnosticError.corrupt }
		ready = true
	}

	private func trim(to maxFiles: Int) throws {
		while numbers.count > maxFiles {
			try fm.removeItem(at: url(numbers[0]))
			let evicted = numbers.removeFirst()
            hints.removeValue(forKey: evicted); hot.removeAll { $0.0.segment == evicted }
		}
		if numbers.isEmpty { tail.removeAll() }
	}
	func resize(_ size: Int64) throws {
		guard Self.choices.contains(size) else { throw DiagnosticError.invalidLimit }
		try open()
		try trim(to: Int(size) / Self.segmentBytes - 2)
		exportEpoch = UUID(); hot.removeAll(); limit = size
	}

	private func publish(_ data: Data, to dest: URL) throws {
		guard data.count <= Self.segmentBytes else { throw DiagnosticError.corrupt }
		let fd = pending.path.withCString { posixOpen($0) }
		guard fd >= 0 else { throw DiagnosticError.inaccessible }
		let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
		do {
			try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
			guard rename(pending.path, dest.path) == 0 else { throw DiagnosticError.inaccessible }
		} catch {
			try? handle.close(); try? fm.removeItem(at: pending); throw error
		}
	}
	private func posixOpen(_ path: UnsafePointer<CChar>) -> Int32 {
		#if canImport(Darwin)
		return Darwin.open(path, O_WRONLY | O_NOFOLLOW | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
		#else
		return Glibc.open(path, O_WRONLY | O_NOFOLLOW | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
		#endif
	}

	func append(_ events: [DiagnosticEvent]) throws {
		try open()
		var batch = Data()
		func commit() throws {
			guard !batch.isEmpty else { return }
			if let last = numbers.last, tail.count + batch.count <= Self.segmentBytes {
				var replacement = tail; replacement.append(batch)
				try publish(replacement, to: url(last)); tail = replacement
			} else {
				guard (numbers.last ?? 0) < Int64.max else { throw DiagnosticError.corrupt }
				let next = (numbers.last ?? -1) + 1
				try trim(to: slots - 1)
				try publish(batch, to: url(next))
				numbers.append(next); tail = batch
			}
			batch.removeAll(keepingCapacity: true)
		}
		for event in events {
			let line = try enc.encode(event)
			if batch.count + line.count + 1 > Self.segmentBytes { try commit() }
			batch.append(line); batch.append(10)
		}
		try commit()
	}

	func summary() throws -> DiagnosticSummary {
		var allocated: Int64 = 0, fileCount = 0
		if fm.fileExists(atPath: root.path) {
			guard (try metadata(root).st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw DiagnosticError.inaccessible }
			for file in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
				let s = try metadata(file)
				guard (s.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw DiagnosticError.corrupt }
				allocated += Int64(s.st_blocks) * 512 // include abandoned .pending until recovered
				if file.pathExtension == "jsonl" { fileCount += 1 }
			}
		}
		return DiagnosticSummary(usedBytes: allocated, limitBytes: limit, files: fileCount, available: true)
	}

	private func events(_ n: Int64) throws -> [DiagnosticEvent] {
		let data = try bytes(n)
		guard data.isEmpty || data.last == 10 else { throw DiagnosticError.corrupt }
		return try data.split(separator: 10).map { try dec.decode(DiagnosticEvent.self, from: Data($0)) }
	}

    /// One bounded segment inspected at a time. Between calls the outer service
    /// yields the serial writer to lifecycle records. Appends to the tail never
    /// join a read in progress; erasure/rotation cannot produce a mixed page.
    func pageChunk(_ n: Int64, plan: ExportPlan, filter: DiagnosticFilter,
                   before: DiagnosticCursor?, count: Int) throws -> [DiagnosticRow] {
        guard plan.epoch == exportEpoch else { throw DiagnosticError.outputConflict }
        if let before, n > before.segment { return [] }
        let st = try metadata(url(n))
        guard (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              st.st_size >= 0 && st.st_size <= Self.segmentBytes else { throw DiagnosticError.corrupt }
        let stamp = Stamp(st)
        let limit = max(1, min(250, count))
        let captured = n == plan.segments.last ? plan.tailLength : Int(st.st_size)
        let key = HotKey(segment: n, stamp: stamp, length: captured, filter: filter,
                         before: before?.segment == n ? before?.line : nil, limit: limit)
        if let rows = hot.first(where: { $0.0 == key })?.1 { return rows }
        if let hint = hints[n], hint.0 == stamp, hint.1.excludes(filter) { return [] }
        let data = try bytes(n)
        let length = n == plan.segments.last ? plan.tailLength : data.count
        guard length <= data.count, length == 0 || data[length-1] == 10 else { throw DiagnosticError.corrupt }
        // Validate the complete captured segment. A partial or malformed row
        // remains an error, including when a matching row occurs earlier.
        var matches: [DiagnosticRow] = [], facts = Facts()
        let lines = data.prefix(length).split(separator: 10)
        let upper = min(key.before ?? lines.count, lines.count)
        var lastJob: UUID?, lastError: UUID?
        for i in lines.indices.reversed() {
            let event = try dec.decode(DiagnosticEvent.self, from: Data(lines[i]))
            facts.insert(event, lastJob: &lastJob, lastError: &lastError)
            if i < upper && matches.count < limit && filter.accepts(event) {
                matches.append(DiagnosticRow(cursor: DiagnosticCursor(segment: n, line: i), event: event))
            }
        }
        // A prefix of a subsequently extended tail cannot describe the full file.
        // Atomic replacements by any other writer also invalidate the hint.
        if length == data.count, Int64(length) == stamp.size, Stamp(try metadata(url(n))) == stamp {
            hints[n] = (stamp, facts)
            if !matches.isEmpty && matches.count <= 125 {
                if hot.count == 2 { hot.removeFirst() }
                hot.append((key, matches))
            }
        }
        return matches
    }

    func page(_ filter: DiagnosticFilter, before: DiagnosticCursor?, count: Int) throws -> [DiagnosticRow] {
        let plan = try exportPlan(), limit = max(1,min(250,count))
        var result: [DiagnosticRow] = []
        for n in plan.segments.reversed() where before == nil || n <= before!.segment {
            result += try pageChunk(n, plan: plan, filter: filter, before: before, count: limit-result.count)
            if result.count == limit { break }
        }
        return result
    }

	func clear(_ filter: DiagnosticFilter) throws {
		try open()
		exportEpoch = UUID(); hot.removeAll()
		if filter.job == nil && !filter.errorsOnly { try trim(to: 0); return }
		for n in numbers {
            // Same generation and definitely no matching event: no payload read,
            // re-encoding or rewrite. Unknown or replaced files are fully checked.
            if let hint = hints[n], hint.1.excludes(filter), hint.0 == Stamp(try metadata(url(n))) { continue }
			let list = try events(n), kept = list.filter { !filter.accepts($0) }
			guard list.count != kept.count else { continue }
            hints.removeValue(forKey: n)
			if kept.isEmpty {
				try fm.removeItem(at: url(n)); numbers.removeAll { $0 == n }
			} else {
				var data = Data()
				for event in kept { data.append(try enc.encode(event)); data.append(10) }
				try publish(data, to: url(n))
			}
		}
		tail = try numbers.last.map(bytes) ?? Data()
	}

	struct ExportPlan {
		let segments: [Int64]
		let tailLength: Int
		let epoch: UUID
	}

	func exportPlan() throws -> ExportPlan {
		try open()
		return ExportPlan(segments: numbers, tailLength: tail.count, epoch: exportEpoch)
	}

	func exportChunk(_ n: Int64, plan: ExportPlan, filter: DiagnosticFilter, includeLocal: Bool = false) throws -> Data {
		guard plan.epoch == exportEpoch else { throw DiagnosticError.outputConflict }
		let data = try bytes(n) // evicted during export: abort rather than publish a partial file
		let count = plan.segments.last == n ? plan.tailLength : data.count
		guard count <= data.count, count == 0 || data[count - 1] == 10 else { throw DiagnosticError.corrupt }
		var sanitized = Data()
		for row in data.prefix(count).split(separator: 10) {
			var event = try dec.decode(DiagnosticEvent.self, from: Data(row))
			if !includeLocal { event.local = nil }
			if filter.accepts(event) { sanitized.append(try enc.encode(event)); sanitized.append(10) }
		}
		return sanitized
	}
}
