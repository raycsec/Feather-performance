# Local OTA transport acceptance

Run `Tests/OTATransport/run.sh` on Linux or macOS (Swift + Python 3). The runner uses temporary synthetic ZIP/ZIP64 files. It compiles the **production** range parser, descriptor reader, bounded transfer and coverage ledger. Tests compare the payload with a peer's received bytes; a deliberately small connected socket buffer and a non-consuming peek prove the first write is pending before any progress is reported. Separate tests exercise partial writes followed by failure, overlapping/out-of-order retries, exact suffix/open ranges, withheld stream end, concurrent admission limits, cancellation, timeout, pathname replacement, truncation, fragmented ranges and a tail read **past 4 GiB**. The sparse case is an offset/correctness check, not a performance measurement.

The production Vapor 4.104.0 adapter uses [the counted async body](https://github.com/vapor/vapor/blob/4.104.0/Sources/Vapor/Response/Response%2BBody.swift) and awaits [each socket write](https://github.com/vapor/vapor/blob/4.104.0/Sources/Vapor/HTTP/Server/HTTPServerResponseEncoder.swift). Only then is the corresponding byte interval credited. Two response streams per session; one pending body write per stream (separate bounded Vapor/user/kernel copies). Small ranges retain the 128 KiB baseline. For ranges ≥4 MiB, the actual response begins at 128 KiB, then grows through 256 to 512 KiB only after three fast full writes per step on a single active response with healthy memory, power and thermal state. A slow acknowledgement (≥24 ms) halves the next request with an eight-write cooldown. Memory warnings, low power, thermal pressure, unknown headroom or competing responses reduce the next bulk read to ≤64 KiB. No prefetch or second pending write, synthetic progress, new network range, changed TLS policy, or device-install concurrency. A partial/disconnected request cannot unlink the caller's file. The caller must provide a leased immutable final IPA (a read-only descriptor pins the inode, not the contents of a concurrently modified file).

**Separate Apple acceptance required**: build the project using the project lockfile. On an authorized device, import a valid pre-existing system-trusted localhost identity through Installation settings; an absent, untrusted, expired, wrong-name or mismatched identity must fail without starting a listener. No debug trust root or certificate bypass. Test one authorized, correctly provisioned app, system confirmation/cancellation, and an intentionally ineligible synthetic app. Inspect the file transfer state separately from the OS result. Lock/background or terminate during a request, confirm interruption/retry or bounded expiry, and confirm unrelated jobs/files remain untouched. Do not log or publish a real manifest URL, app metadata, user IPA, credentials or pairing file. The portable test does **not** validate TLS, Apple installation policy, background execution or a device result.


**Comparable transfer measurement:** `budget_loopback.py` calls the production C decision with actual elapsed `sendall` time and verifies all 16,777,216 bytes at a real TCP loopback peer. Six alternating fixed/adaptive trials use one file and address family; the checkout's [reference observation](adaptive-loopback.json) records application-level *body writes* and wall time (including peer SHA). These are **completion/read scheduling counts, not TCP packet counts, on-device goodput or an installation result**. The Python producer doesn't exercise Vapor, TLS, pending async Swift callbacks or iOS. The recorded 16 MiB trial medians were **128 → 36 body calls** and **27.834 → 28.732 ms**; this small fixture shows fewer handoffs, not faster median wall time. No speed threshold in CI. The Swift suite separately drives the production body reader with a socket that initially refuses to drain, a real multi-MiB file and a mid-transfer headroom downgrade, checking exact bytes, no early coverage, bounds and cancellation.

### Finite leases for large transfers and foreground confirmation

Waiting for the foreground does not start a listener or monopolize the final
device lane. Resume checks the same finite 30-minute readiness deadline and
re-acquires the lane before opening the normal system prompt; iOS may suspend
the app and the check runs when execution resumes. An actual prompt gets 15
minutes for the first body. Once a body starts, only successfully awaited
writes count as activity; 180 seconds without one is a stall, even if a HEAD or
another range was admitted. A 1–48 hour ceiling based on length (256 KiB/s +
15 minutes, clamped) bounds repeated overlapping retries. Successful full
coverage/end starts a fixed two-minute final retry window; metadata and retries
cannot keep it alive indefinitely. Closing, source invalidation, cancellation
and an expired user authorization never become automatic installs. These are
server retention policies, **not** an iOS execution grant, client receipt,
speed estimate, or installation result.

`lease_test.c` uses the production clock policy: a synthetic 30 GiB transfer
modeled at 4 MiB/s completes its 7,680-second active phase without the former
unconditional one-hour cutoff (not a 30 GiB throughput benchmark). It checks
readiness, unrenewed prompts, stalled writes, post-delivery retries, giant-size
clamping and overflow. The Swift host suite also exercises the real body/Range
path with deterministic elapsed time, cancellation, short writes and a socket
sink. UI transitions, actual system approval, background execution and paired
device installation require separate Apple testing.
