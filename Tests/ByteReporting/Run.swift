import Foundation

@MainActor final class Trace {
    var messages: [String] = []
    var samples: [Int64] = []
    func sample(_ current: Int64, _ total: Int64) {
        precondition(total == 1_000_000 && (0...total).contains(current))
        samples.append(current)
        messages.append("bytes")
    }
}

@main struct Exercise {
    @MainActor static func main() async throws {
        // Model a withheld main-actor timer and a busy serial app URLSession
        // delegate. Count real scheduling decisions, not guessed wall-time speedup.
        let mailbox = DownloadProgressMailbox<Int>()
        var signals = 0, timers = 0
        for i in 0..<1_000_000 {
            let result = mailbox.offer(i, for: i % 4)
            if result.signal { signals += 1 }; if result.arm { timers += 1 }
        }
        precondition(signals == 1 && timers == 1)
        precondition(mailbox.take(3) == 999_999 && mailbox.take(3) == nil)
        precondition(Set(mailbox.finishEventCycle()) == Set([999_996,999_997,999_998]))
        let nextCycle = mailbox.offer(1, for: 77)
        precondition(nextCycle.signal && !nextCycle.arm)
        precondition(mailbox.takeTimer() == [1])
        let nextTick = mailbox.offer(2, for: 77)
        precondition(!nextTick.signal && nextTick.arm)
        precondition(mailbox.take(77) == 2 && mailbox.takeTimer().isEmpty)
        print("PASS: 1M callbacks/4 downloads -> 1 main timer + 1 cycle marker; terminal and OS event barriers retain last counters")
        let trace = Trace()
        let gate = ByteSampleGate { trace.sample($0, $1) }
        // Block just this actor as a deterministic stand-in for OS suspension.
        // One million native callback invocations must queue no main task per chunk.
        for i in 0...1_000_000 { gate.offer(Int64(i), 1_000_000) }
        precondition(trace.samples.isEmpty)
        gate.finish()
        trace.messages.append("next")
        let frozen = trace.samples
        precondition(frozen == [1_000_000])
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { for _ in 0..<10_000 { gate.offer(1, 1_000_000) } } }
        }
        gate.finish()
        try await Task.sleep(nanoseconds: 250_000_000)
        precondition(trace.samples == frozen && trace.messages.last == "next")

        // Running workloads really publish a partial sample; the barrier also flushes the last.
        let fresh = ByteSampleGate { trace.sample($0, $1) }
        fresh.offer(13, 1_000_000)
        for _ in 0..<40 {
            if trace.samples.last == 13 { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(trace.samples.last == 13)
        fresh.offer(55, 1_000_000); fresh.finish()
        precondition(trace.samples.suffix(2) == [13, 55])
        print("PASS: bounded callbacks, cross-actor closure barrier, late callback rejection and actual partial samples")
    }
}
