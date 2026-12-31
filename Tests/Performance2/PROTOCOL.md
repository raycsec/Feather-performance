# Phase 2 performance gate (frozen before candidate measurements)

* Baseline: unmodified shipped-source identity revision `cfa3fc10336332c81ca4975099cb34dc234d1d0f`; compare the **direct** production route in both revisions, not baseline legacy extraction vs candidate. Same compiler/system libs, optimization, pinned dependency, OS, CPU allocation and disk. No forced eviction of the OS page cache. Empty CAS and new native processes per trial, same hashed input, auto adaptive ZIP (-2). No concurrent benchmark jobs on host.
* Primary data-path workload: existing `Tests/Snapshots/bench_pinned.py` mixed dense 16-group fixture (70 files, 137,367,259 logical bytes). Paths, bytes, timestamp, synthetic executable, duplicate data, real PNG, opaque data, compressible text, medium-entropy data and modes unchanged. End-to-end from pinned input fingerprint through direct import, durable object publication, authenticated metadata read, native export and independent Python ZIP/CRC + every file SHA/mode/size validation. Includes launch, sampler and filesystem cleanup as in prior native harness. Does **not** include a system install, network, SwiftUI, Core Data, device signing or an actual iPhone.
* Eight paired alternating baseline/candidate trials (AB/BA). Report all raw rows, medians, nearest-rank P95 (small sample), process CPU/read/write, native peak RSS, peak allocated working bytes, final IPA size and discarded errors. Use exact same test harness source per arm when measuring changes to the product. Same-total-output throughput ratio = old time/new time; time reduction = 1-new time/old time. >=1.5x vs >=2x correspond to distinct targets; do not claim either unless measured. Any dev/pilot sample is separate. Require equivalent output contents and no worsening of durable uniqueness. Prefer <=2% IPA size increase for this corpus; report RSS tradeoffs. Protect integrity and cancellation. Separate per-stage/subtask wins, pathological counterexamples and true-device limitations.
* Independent controls: small packages, incompressible payload, highly repetitive content, mixed sections within one file, corruption, cancellation, low space and 64-bit boundaries. If an implementation has an adverse CPU/memory/storage case, bound it, add an automatic fallback or reject it. Older/pressured devices must keep a serial route. No extrapolation from sparse archives to dense 20/30 GiB devices or from Linux/CI to A19 Pro. Compare the real end-user route on an authorized iPhone under a controlled device/OS/thermal/power profile before claiming whole-app acceleration.

### P7 ARM host attempt: zero timing samples

[Run 52972906280, simulator job 164030378487](https://github.com/raycsec/Feather-performance/actions/runs/52972906280/job/164030378487)
used the `macos-26-arm64` image. The native macOS step checked out baseline
`cfa3fc1` and candidate `754d559`. At 14:21:48 UTC the CRC probe did **not**
compile: Clang could not find the SDK's `string.h` (FARCRCBackend.h:9).
No pair started; there is no attested throughput, CRC-backend selection, or
performance regression result. The separate simulator import assertion at
FeatherSmoke.swift:84 had already failed; it is not a data-path measurement.

The compiler launcher now supplies the selected Xcode **macOS** `-isysroot`
and `-arch arm64` to the probe, both arms' native compilation, and linking.
The portable launcher test checks argument forwarding, not the Apple SDK.
Only a subsequent completed, attested native host run can supply timings;
even that would not certify an A19 Pro device.
