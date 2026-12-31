import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct TestFailure: Error { let message: String; init(_ message: String) { self.message = message } }
func check(_ expression: @autoclosure () throws -> Bool, _ message: String) throws {
	if try !expression() { throw TestFailure(message) }
}
func refuses(_ operation: () throws -> Void) throws {
	do { try operation() } catch { return }
	throw TestFailure("operation that should have been rejected succeeded")
}

actor Gate {
	private var entered = false
	private var waiting: CheckedContinuation<Void, Never>?
	private var resume: CheckedContinuation<Void, Never>?
	func block() async {
		entered = true
		waiting?.resume()
		waiting = nil
		await withCheckedContinuation { resume = $0 }
	}
	func awaitEntry() async {
		if entered { return }
		await withCheckedContinuation { waiting = $0 }
	}
	func release() { resume?.resume(); resume = nil }
}

private final class Room: @unchecked Sendable {
	private let lock = NSLock()
	private var value = true
	func check() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
	func constrain() { lock.lock(); value = false; lock.unlock() }
}

// Deliberately revoke a synthetic generation on its final whole-tree check.
// Neither iOS, external media, a real signature, nor a TLS identity is involved.
private final class RevokedSource: OTAByteSource, @unchecked Sendable {
    let size:Int64=73
    let invalidatesOnReadError=true
    private let lock=NSLock()
    private var checks=0,stopped=false
    private func advance()->Bool {lock.lock();defer{lock.unlock()};checks+=1;return checks>1}
    func validate() async throws {if advance(){throw OTATransportError.unavailable}}
    func read(offset:Int64,count:Int) async throws -> Data {Data(repeating:3,count:count)}
    func cancel(){lock.lock();stopped=true;lock.unlock()}
    var wasStopped:Bool {lock.lock();defer{lock.unlock()};return stopped}
}
// Deterministic host time for the real payload life cycle and Range admissions.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: UInt64 = 0
    var now: UInt64 { lock.lock(); defer { lock.unlock() }; return seconds * 1_000_000_000 }
    func set(_ value: UInt64) { lock.lock(); seconds = value; lock.unlock() }
}
private final class SparseTransportFixture: OTAByteSource, @unchecked Sendable {
    let size: Int64 = 30 << 30
    let invalidatesOnReadError = false
    func read(offset: Int64, count: Int) async throws -> Data { Data(repeating: 7, count: count) }
    func validate() async throws {}
    func cancel() {}
}
@main enum TransportTests {
	static func main() async throws {
		// A regression leaving a writer blocked must fail rather than hang CI.
		_ = alarm(45)
		let url = URL(fileURLWithPath: CommandLine.arguments[1])
		let fixture = try Data(contentsOf: url)
		let n = Int64(fixture.count)
		try check(n > 4 * Int64(OTAPayload.chunkSize), "fixture must span several chunks")
		try check(try OTARange.parse(nil, size: n) == 0..<n, "full request")
		for input in ["bytes=3-5", "bytes=3-999999999", "bytes=6-", "BYTES=-8", "bytes=-999999999"] {
			let want: Range<Int64>
			switch input {
			case "bytes=3-5": want = 3..<6
			case "bytes=3-999999999": want = 3..<n
			case "bytes=6-": want = 6..<n
			case "BYTES=-8": want = n-8..<n
			default: want = 0..<n
			}
			try check(try OTARange.parse(input, size: n) == want, "range: \(input)")
		}
		for bad in ["bytes=-0", "bytes=-", "bytes=2-1", "bytes=9999999-", "bytes=+1-2",
		            "bytes=1-2,4-5", "bytes=1-2-3", "bytes= 1-2", "bytes=9223372036854775808-"] {
			try refuses { _ = try OTARange.parse(bad, size: n) }
		}
		try check(try OTARange.parse("bytes=9223372036854775806-9223372036854775807", size: .max)
			== (Int64.max-1)..<Int64.max, "bound overflow")

        let source=RevokedSource(), sealed=try OTAPayload(source:source)
        var wrote=false,finished=false
        do {
            try await sealed.admit(0..<sealed.size).stream(write:{_ in wrote=true},finish:{finished=true})
            throw TestFailure("source invalidated but finished response")
        } catch OTATransportError.unavailable {}
        try check(!wrote && !finished && source.wasStopped && sealed.snapshot.invalidated && !sealed.snapshot.open,
                  "final bytes escaped generation check or source was left open")
        try refuses {_ = try sealed.admit(0..<1)}
        sealed.close();sealed.close()

        // An active writer, not a HEAD, controls the phase. The older policy
        // dropped all sessions after 3600 s regardless of acknowledged writes.
        let clock = TestClock()
        let long = try OTAPayload(source: SparseTransportFixture(), clock: { clock.now })
        clock.set(720); try check(long.claimSystemPrompt(), "foreground preparation should outlive two minutes")
        clock.set(1100)
        for i in 0..<80 {
            clock.set(UInt64(1100 + i*60))
            let pos = Int64(i)
            try await long.admit(pos..<pos+1).stream(write: { b in try check(b == Data([7]), "byte") }, finish: {})
            try check(!long.expireIfNeeded(), "acknowledged large transfer lost lease at hour boundary")
        }
        try check(long.snapshot.sent == 80 && !long.snapshot.delivered, "range coverage across hour")
        clock.set(1100 + 79*60 + 179)
        _ = try long.admit(0..<1)   // HEAD-style admission must not extend the stall window
        clock.set(1100 + 79*60 + 180)
        try refuses { _ = try long.admit(0..<1) }
        try check(long.expireIfNeeded(), "stalled accepted range did not release")
        let hanging = try OTAPayload(source: SparseTransportFixture(), clock: { clock.now })
        let base = clock.now/1_000_000_000
        clock.set(base + 1799); _ = try hanging.admit(0..<1)
        clock.set(base + 1800)
        try check(!hanging.claimSystemPrompt() && hanging.expireIfNeeded(), "late foreground must not pop an expired URL")
		let p = try OTAPayload(url: url), other = try OTAPayload(url: url)
		let k = Int64(OTAPayload.chunkSize)
		func transmit(_ r: Range<Int64>, via p: OTAPayload) async throws {
			var offset = Int(r.lowerBound)
			try await p.admit(r).stream(write: { bytes in
				try check(!bytes.isEmpty && bytes.count <= OTAPayload.chunkSize, "chunk bound")
				try check(bytes == fixture[offset..<(offset + bytes.count)], "file bytes/position")
				offset += bytes.count
			}, finish: { try check(offset == Int(r.upperBound), "length") })
		}

		let gate = Gate()
		let pending = Task {
			var count = 0
			try await p.admit(0..<n).stream(write: { bytes in
				count += 1
				if count == 1 {
					try check(bytes == fixture.prefix(Int(k)), "first bytes")
					await gate.block()
				} else {
					try check(count == 2 && p.snapshot.sent == k, "first write completed only")
					throw OTATransportError.busy // simulated failed second write
				}
			}, finish: { throw TestFailure("ended after failed write") })
		}
		await gate.awaitEntry()
		try check(p.snapshot.sent == 0 && !p.snapshot.delivered, "no advancement while writer is suspended")
		await gate.release()
		do { try await pending.value; throw TestFailure("lost writer error") } catch OTATransportError.busy {}
		try check(p.snapshot.sent == k && !p.snapshot.delivered, "failed write must not count")
		try await transmit(n-77..<n, via: p)
		try await transmit(n-50..<n, via: p)
		try check(p.snapshot.sent == k+77 && !p.snapshot.delivered, "out-of-order duplicated suffix")
		try await transmit(1..<k+8, via: p)
		try check(p.snapshot.sent == k+85, "partial overlap counted twice")
		try await transmit(k..<n-33, via: p)
		try check(p.snapshot.sent == n && p.snapshot.delivered, "union delivered")
		try await transmit(0..<n, via: p)
		try check(p.snapshot.sent == n && other.snapshot.sent == 0, "retry or session contamination")
		p.close(); p.close()
		try refuses { _ = try p.admit(0..<4) }

		let canceled = Gate()
		let t = Task {
			try await other.admit(0..<n).stream(write: { _ in await canceled.block() }, finish: {})
		}
		await canceled.awaitEntry()
		t.cancel(); await canceled.release()
		do { try await t.value; throw TestFailure("ignored task cancellation") } catch is CancellationError {}
		try check(other.snapshot.sent == k && !other.snapshot.delivered, "only already-written bytes on cancellation")
		let gate2 = Gate()
		let duringClose = Task {
			try await other.admit(k..<n).stream(write: { _ in await gate2.block() }, finish: {})
		}
		await gate2.awaitEntry()
		other.close()
		await gate2.release()
		do { try await duringClose.value; throw TestFailure("ignored close") } catch OTATransportError.closed {}
		try check(other.snapshot.sent == k && !other.snapshot.delivered, "closed job emitted new progress")

		let stalled = try OTAPayload(url: url)
		var a: OTATransfer? = try stalled.admit(0..<3), b: OTATransfer? = try stalled.admit(0..<3)
		try check(a != nil && b != nil, "two independent attempts")
		try refuses { _ = try stalled.admit(0..<3) }
		a = nil; b = nil
		try await transmit(3..<17, via: stalled)
		try check(stalled.expireIfNeeded(at: UInt64.max), "must expire stalled session")
		try check(!stalled.expireIfNeeded(at: UInt64.max), "expiry once")
		try refuses { _ = try stalled.admit(0..<3) }
		try check(try Data(contentsOf: url) == fixture, "transport altered or deleted IPA")

		// Kernel-backed sink: send all chunks to a real connected socket and
		// compare the peer's received bytes, not just payload length.
		try await socketRoundTrip(url: url, fixture: fixture)

		// Actual production pread/stream/range coverage on a multi-MiB file, not a timing gate.
		let bulkURL = url.deletingLastPathComponent().appendingPathComponent("bulk.ipa")
		var input = Data()
		for _ in 0..<10 { input.append(fixture) }
		try input.write(to:bulkURL)
		let room = Room()
		let bulk = try OTAPayload(url:bulkURL,hasHeadroom:{ room.check() })
		var received = 0, writes = 0
		try await bulk.admit(0..<bulk.size).stream(write:{ bytes in
			try check(bytes == input[received..<received+bytes.count], "adaptive bytes/position")
			try check(bytes.count <= Int(FOTA_MAX), "adaptive read exceeded bound")
			if writes >= 6 { try check(bytes.count <= Int(FOTA_MIN), "did not shrink next read under pressure") }
			received += bytes.count; writes += 1
			if writes == 6 { room.constrain() }
		},finish:{})
		try check(received == input.count && bulk.snapshot.delivered, "adaptive transfer coverage")
		bulk.close()
		try await socketRoundTrip(url:bulkURL,fixture:input,bulk:true)
		print("PASS: ordered adaptive production body reader, resource backoff, bounded socket and exact peer bytes")

		let finishFailed = try OTAPayload(url: url)
		do {
			try await finishFailed.admit(0..<n).stream(write: { _ in }, finish: { throw OTATransportError.busy })
			throw TestFailure("lost response framing error")
		} catch OTATransportError.busy {}
		try check(finishFailed.snapshot.sent == n && !finishFailed.snapshot.delivered, "failed end marked delivered")
		try await transmit(0..<n, via: finishFailed)
		try check(finishFailed.snapshot.delivered, "successful retry")
		finishFailed.close()

		let fragmented = try OTAPayload(url: url)
		for x in 0..<512 {
			let i = 1 + Int64(x * 3)
			try await transmit(i..<i+1, via: fragmented)
		}
		try refuses { _ = try fragmented.admit(2000..<2001) }
		try await transmit(0..<n, via: fragmented)
		try check(fragmented.snapshot.sent == n && fragmented.snapshot.delivered, "fragmentation cap must permit full retry")
		fragmented.close()

		let largeURL = url.deletingLastPathComponent().appendingPathComponent("large.ipa")
		let large = try OTAPayload(url: largeURL)
		let big: Int64 = 1 << 32
		let high = try OTARange.parse("bytes=4294967296-", size: large.size)
		try check(high.lowerBound == big && (1...4096).contains(high.upperBound - big), "large-file range")
		var highBytes = Data()
		try await large.admit(high).stream(write: { highBytes.append($0) }, finish: {})
		try check(highBytes.starts(with: [0x50, 0x4b, 0x03, 0x04]) && highBytes.range(of: Data("AFTER_4GiB".utf8)) != nil,
			"offset > UInt32.max must not wrap to sparse zero prefix")
		try check(large.snapshot.sent == Int64(highBytes.count) && !large.snapshot.delivered, "sparse tail is partial only")
		large.close()

		let shortened = url.deletingLastPathComponent().appendingPathComponent("short.ipa")
		try fixture.write(to: shortened)
		let cut = try OTAPayload(url: shortened)
		let h = try FileHandle(forWritingTo: shortened)
		try h.truncate(atOffset: UInt64(k + 1)); try h.close()
		do {
			try await cut.admit(0..<n).stream(write: { _ in }, finish: {})
			throw TestFailure("silent success after unexpected EOF")
		} catch OTATransportError.unavailable {}
		try check(cut.snapshot.sent == k+1 && !cut.snapshot.delivered, "premature EOF progress")
		cut.close()

		let pinned = try OTAPayload(url: url)
		try Data([8, 4]).write(to: url, options: .atomic)
		try await transmit(0..<n, via: pinned)
		pinned.close()
		try check(try Data(contentsOf: url) == Data([8, 4]), "reopened/replaced caller's pathname")
		let empty = url.deletingLastPathComponent().appendingPathComponent("empty.ipa")
		try Data().write(to: empty)
		try refuses { _ = try OTAPayload(url: empty) }
		let symlink = url.deletingLastPathComponent().appendingPathComponent("link.ipa")
		try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: url)
		try refuses { _ = try OTAPayload(url: symlink) }
		print("PASS: range bounds, pinned bytes, two-session isolation, overlap/failed writes, cancellation, expiry, bounded backpressure and socket peer equality")
	}

	static func socketRoundTrip(url: URL, fixture: Data, bulk: Bool = false) async throws {
		#if canImport(Darwin)
		let kind = SOCK_STREAM
		#else
		let kind = Int32(SOCK_STREAM.rawValue)
		#endif
		var fds: [Int32] = [-1, -1]
		guard socketpair(AF_UNIX, kind, 0, &fds) == 0 else { throw TestFailure("socketpair") }
		let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
		let writer = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
		var small: Int32 = 4096
		try check(setsockopt(fds[1], SOL_SOCKET, SO_SNDBUF, &small, socklen_t(MemoryLayout<Int32>.size)) == 0, "socket send buffer")
		let p = try OTAPayload(url: url, hasHeadroom:{ bulk })
		let queue = DispatchQueue(label: "ota.test.socket")
		let task = Task {
			try await p.admit(0..<p.size).stream(write: { bytes in
				try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
					queue.async {
						do { try writer.write(contentsOf: bytes); done.resume() } catch { done.resume(throwing: error) }
					}
				}
			}, finish: { try writer.close() })
		}
		// Observing a byte *without consuming it* confirms the first
		// 128 KiB chunk is actually in a write on a much smaller socket.
		let peek = await Task.detached { () -> Int in
			var b: UInt8 = 0
			return recv(reader.fileDescriptor, &b, 1, Int32(MSG_PEEK))
		}.value
		try check(peek == 1 && p.snapshot.sent == 0, "blocked socket must not advance coverage")
		let received = try await Task.detached { try reader.readToEnd() }.value
		try await task.value
		try reader.close()
		try check(received == fixture && p.snapshot.sent == p.size && p.snapshot.delivered, "peer bytes after drain")
	}
}
