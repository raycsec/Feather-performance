# Validation boundaries

**Trigger.** Enable Actions in the authorized **public** fork `raycsec/Feather-performance`.
On `work/performance-background`, include `[ci-ready]` in the **head commit message** for a push to run the gate; ordinary WIP pushes neither run it nor cancel a ready build. `Feather performance CI` uses standard Linux/macOS runners,
read-only repository access, a pinned checkout and artifact action, no secrets, and no release
or deployment. It refuses private repositories (no paid fallback) and the upstream repository.
Manual dispatch selects the same branch and is only available after the workflow is known
on the repository's default branch. A skipped job is **not** a passing build. No live runner or
Apple account is needed to run the portable checks locally.

| Check | What it establishes | What it cannot establish |
| --- | --- | --- |
| `python3 Tests/Integration/test_ipa.py` (Linux/macOS) | The ZIP/plist checker accepts a synthetic layout and rejects missing envelope, host mismatch, bad embed, key/profile filenames and unexpected paths. | A folder named `_CodeSignature` is **not** a valid signature. No build or launch. |
| `check_stream_patch.py` after preparing submodules | Fixed dependency revision, no whole-IPA read, bounded 1 MiB writes, individual staging cleanup, unchanged pairing/installation invocation, non-nil signer callback. | Source contract only; no real device, peak RSS measurement or signer invocation. |
| `Tests/ArchiveIO/run.sh`, storage and operation tests | Production reader and storage code on synthesized input, filesystem failure/cancellation cases and ledger transitions. `Tests/OTATransport/run.sh` exercises bounded range reads and retry accounting on a temporary file; Linux large case is sparse, not an on-device benchmark. | APFS clone behavior depends on filesystem; no OS background-time guarantee. |
| `mac_ipa.py … fixtures` on macOS | Locally compile a tiny unsigned executable, optionally ad-hoc-sign, package and extract via the production reader. `codesign` must reject the unsigned case, accept the ad-hoc one and reject it after a sealed resource changes. | No developer identity, trust, profile, deployment, or unrelated apps involved. |
| Release `xcodebuild` + `mac_ipa.py … adhoc-check` (disposable only) | Generic arm64 iPhoneOS app/embedded widget compile. Production IPA writer and reader; real Build Settings + packaged, extracted entitlements, identifiers, OS floors, nested code signature and versions verified. | It is **not** an App Store, distribution, or development-signed build; a green result does not prove installation, successful on-device signing or Dynamic Island presentation. |

Use the exact local commands in [the workflow](../../.github/workflows/feather-performance.yml)
on a Mac with Xcode 26.3 (17C529, iPhoneOS SDK 26.2); initialize pinned submodules and substitute a temporary directory
for `RUNNER_TEMP`. Run `bash Scripts/prepare-performance.sh` after checkout to apply the pinned device-transfer patch.
Build with the **project** lockfile, not the workspace's different pins.
Dependencies include SwiftPM source checkouts and checksummed binary XCFrameworks. Do not use
the original upstream `make`/release recipe: that revision fetches external TLS key material and modifies the
bundle after signing. The fork’s revised local packaging path excludes these downloads; CI directly invokes the checked writer and Apple tools instead. Download the **Feather-unsigned** Actions artifact within **1 day**: extract the outer artifact ZIP
to get `Feather-unsigned.ipa`, `Feather-unsigned.ipa.sha256`, and `Feather-unsigned.verification.json`.
Run `shasum -a 256 -c Feather-unsigned.ipa.sha256` in that folder. This user IPA carries **no
profile, signature envelope, or LC_CODE_SIGNATURE in any Mach-O slice**, including host, widget,
and embedded frameworks. A separate ad-hoc copy is signed only for integrity tests and is discarded.
The JSON verifies source commit, whole IPA digest/size, iPhoneOS versions/architecture, identifiers,
WidgetKit and Live Activity plist support. Signed entitlements cannot exist in an unsigned build;
the independent ad-hoc test checks intended entitlements. The IPA is not device-installable as-is. A failure during package verification produces no IPA artifact.

**On-device acceptance is separate.** On devices owned/authorized for the test, use your
normal Xcode development provisioning for the host and embedded extension. Keep identities,
profiles, keys, pairing files and personal IPAs off CI. Test only apps you own or may modify:

- Compare the same representative large archive on the same device/OS, build mode, storage
  headroom and thermal state. Record wall time, peak memory, free disk before/during/after,
  logical versus allocated bytes, and phase of any failure. Repeat; do not claim a speedup from
  a sparse zero-filled CI file.
- Foreground/background/lock/unlock, cancellation, expiration and termination, and relaunch:
  only completed jobs appear complete, interrupted work is reported honestly, temporary files
  for that job can be removed, and existing user data remains intact. A Live Activity does not
  confer additional runtime.
- iOS 16.0 host fallback; 16.1+ with Live Activities enabled/disabled; Lock Screen plus a
  compatible Dynamic Island. Check actual operation/phase, progress changes, terminal cleanup,
  stale state and user cancellation. Confirm no sensitive path or credential is shown.

References: [GitHub runner billing/labels](https://docs.github.com/en/actions/reference/runners/github-hosted-runners),
[runner image](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md),
[Apple code signatures](https://developer.apple.com/library/archive/technotes/tn2206/),
[provisioning and entitlements](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles).

The [independent Linux evidence and pending acceptance list (中文)](REVIEW.zh-CN.md)
records what actually ran before an Apple runner/device became available.

[Simulator UI smoke](../SimulatorUI/README.md) checks the actual app separately from the generic iPhoneOS artifact. If that later step fails, the earlier validated unsigned artifact can still exist; neither means a device install passed. [Storage benchmarks (中文)](../../Docs/STORAGE_DESIGN_AND_BENCHMARKS.md) report reproducible per-member verification and actual allocated bytes.

To verify a downloaded package independently: `python3 Tests/Integration/verify_ipa.py --unsigned Feather-unsigned.ipa`. On Linux with `clang` and distro `ld64.lld`, `Tests/Integration/test_ipa.py` compiles the same harmless C program in true linker-ad-hoc and unsigned forms; set `FEATHER_TEST_LD64` to a known LLVM cross-linker if needed. No private key, certificate, personal app, or IPA is required.
