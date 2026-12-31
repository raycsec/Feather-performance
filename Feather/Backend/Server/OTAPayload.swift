// A transfer owns one read-only descriptor, not its pathname or workspace.
// The caller leases the immutable archive until it closes the transport.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum OTATransportError: LocalizedError {
	case identity, metadata, unavailable, invalidRange, busy, closed
	var errorDescription: String? {
		switch self {
		case .identity: return "Import your own valid, system-trusted localhost TLS identity in Installation settings to use local OTA."
		case .metadata: return "The app metadata is incomplete."
		case .unavailable: return "The local OTA transport or its IPA file is unavailable."
		case .invalidRange: return "The requested byte range is not available."
		case .busy: return "The local transfer is busy. Retry later."
		case .closed: return "The local transfer session has ended."
		}
	}
}

struct OTARange {
	static func parse(_ header: String?, size: Int64) throws -> Range<Int64> {
		guard size > 0 else { throw OTATransportError.unavailable }
		guard let header else { return 0..<size }
		guard header.utf8.count <= 128, header.lowercased().hasPrefix("bytes=") else {
			throw OTATransportError.invalidRange
		}
		let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
		guard parts.count == 2 else { throw OTATransportError.invalidRange }
		func number(_ text: Substring) throws -> Int64 {
			guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int64(text)
			else { throw OTATransportError.invalidRange }
			return n
		}
		if parts[0].isEmpty {
			let n = try number(parts[1])
			guard n > 0 else { throw OTATransportError.invalidRange }
			return (size - min(n, size))..<size
		}
		let first = try number(parts[0])
		guard first < size else { throw OTATransportError.invalidRange }
		let last = try parts[1].isEmpty ? size - 1 : min(number(parts[1]), size - 1)
		guard last >= first else { throw OTATransportError.invalidRange }
		return first..<(last + 1)
	}
}

private final class OTAFile: @unchecked Sendable {
	private let handle: FileHandle
	private let io = DispatchQueue(label: "Feather.OTA.read", qos: .utility)
	let size: Int64

	init(url: URL) throws {
		guard url.isFileURL, url.pathExtension.lowercased() == "ipa" else { throw OTATransportError.unavailable }
		let fd = url.withUnsafeFileSystemRepresentation { path in
			path.map { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
		}
		guard fd >= 0 else { throw OTATransportError.unavailable }
		handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
		var info = stat()
		guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_size > 0
		else { throw OTATransportError.unavailable }
		size = Int64(info.st_size)
	}

	func read(offset: Int64, count: Int) async throws -> Data {
		try await withCheckedThrowingContinuation { continuation in
			io.async { [self] in
				var bytes = Data(count: count)
				let received = bytes.withUnsafeMutableBytes { buffer -> Int in
					var n: Int
					repeat { n = pread(handle.fileDescriptor, buffer.baseAddress, count, off_t(offset)) }
					while n < 0 && errno == EINTR
					return n
				}
				guard received > 0 else {
					continuation.resume(throwing: OTATransportError.unavailable)
					return
				}
				bytes.count = received
				continuation.resume(returning: bytes)
			}
		}
	}
}

final class OTAPayload: @unchecked Sendable {
	static let chunkSize = Int(FOTA_BASE) // baseline for small/metadata ranges
	fileprivate let hasHeadroom: @Sendable () -> Bool
	let size: Int64
	private let lock = NSLock()
	private var file: OTAFile?
	private var streams = 0
	private var spans: [Range<Int64>] = []
	private var sent: Int64 = 0
	private var delivered = false
	private let opened = DispatchTime.now().uptimeNanoseconds
	private var touched: UInt64

	init(url: URL, hasHeadroom: @escaping @Sendable () -> Bool = { false }) throws {
		self.hasHeadroom = hasHeadroom
		let file = try OTAFile(url: url)
		self.file = file
		size = file.size
		touched = opened
	}

	// Every admitted range can add at most one span. At the fragmentation
	// cap allow a full retry (at most one extra span, always starts at zero).
	func admit(_ range: Range<Int64>) throws -> OTATransfer {
		lock.lock(); defer { lock.unlock() }
		guard file != nil else { throw OTATransportError.closed }
		guard range.lowerBound >= 0, range.upperBound <= size, !range.isEmpty else {
			throw OTATransportError.invalidRange
		}
		guard streams < 2, spans.count + streams < 512 || range.lowerBound == 0 else {
			throw OTATransportError.busy
		}
		streams += 1
		touched = DispatchTime.now().uptimeNanoseconds
		return OTATransfer(owner: self, range: range)
	}

	fileprivate func release() {
		lock.lock(); defer { lock.unlock() }
		streams -= 1
	}

	fileprivate func readContext() throws -> (file: OTAFile, singleStream: Bool) {
		lock.lock(); defer { lock.unlock() }
		guard let file else { throw OTATransportError.closed }
		return (file, streams == 1)
	}

	fileprivate func acknowledge(_ range: Range<Int64>) throws {
		lock.lock(); defer { lock.unlock() }
		guard file != nil else { throw OTATransportError.closed }
		touched = DispatchTime.now().uptimeNanoseconds
		var start = 0
		while start < spans.count && spans[start].upperBound < range.lowerBound { start += 1 }
		var end = start
		var left = range.lowerBound, right = range.upperBound
		while end < spans.count, spans[end].lowerBound <= right {
			let r = spans[end]
			left = min(left, r.lowerBound)
			right = max(right, r.upperBound)
			sent -= r.upperBound - r.lowerBound
			end += 1
		}
		spans.replaceSubrange(start..<end, with: [left..<right])
		sent += right - left
	}

	fileprivate func ended() {
		lock.lock(); defer { lock.unlock() }
		if file != nil && sent == size { delivered = true }
	}

	struct Snapshot {
		let sent: Int64
		let delivered: Bool
		let open: Bool
	}

	var snapshot: Snapshot {
		lock.lock(); defer { lock.unlock() }
		return Snapshot(sent: sent, delivered: delivered, open: file != nil)
	}

	// Claim expiry atomically with the most recent acknowledged write.
	func expireIfNeeded(at now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool {
		lock.lock(); defer { lock.unlock() }
		guard file != nil, now >= touched,
		      now - touched >= 120_000_000_000 || now - opened >= 3_600_000_000_000 else { return false }
		file = nil
		return true
	}

	func close() {
		lock.lock(); defer { lock.unlock() }
		file = nil
	}
}

// A HEAD response (or dropped response before encoding) never calls stream();
// deinitialization still frees its admission slot.
final class OTATransfer: Sendable {
	private let owner: OTAPayload
	let range: Range<Int64>

	fileprivate init(owner: OTAPayload, range: Range<Int64>) {
		self.owner = owner
		self.range = range
	}
	deinit { owner.release() }

	// No read-ahead: a successful awaited socket write is the ONLY event
	// that advances coverage. An abandoned/failed stream leaves the file
	// available to future Range requests, including overlapping retries.
	func stream(write: (Data) async throws -> Void, finish: () async throws -> Void) async throws {
		var offset = range.lowerBound
		let bulk = range.upperBound - range.lowerBound >= Int64(FOTA_BULK)
		var budget = FOTAInitial()
		while offset < range.upperBound {
			try Task.checkCancellation()
			let context = try owner.readContext()
			let wide = bulk && context.singleStream && owner.hasHeadroom()
			let count = FOTANext(&budget, UInt64(range.upperBound-offset), bulk ? 1 : 0, wide ? 1 : 0)
			let bytes = try await context.file.read(offset:offset, count:Int(count))
			try Task.checkCancellation()
			guard owner.snapshot.open else { throw OTATransportError.closed }
			let start = bulk ? DispatchTime.now().uptimeNanoseconds : 0
			try await write(bytes)
			let elapsed = bulk ? DispatchTime.now().uptimeNanoseconds - start : 0
			let next = offset + Int64(bytes.count)
			try owner.acknowledge(offset..<next)
			offset = next
			if bulk { FOTAAcknowledge(&budget,UInt32(bytes.count),elapsed) }
		}
		try Task.checkCancellation()
		guard owner.snapshot.open else { throw OTATransportError.closed }
		try await finish()
		owner.ended()
	}
}
