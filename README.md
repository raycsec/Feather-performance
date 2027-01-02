# Feather Performance

**2.12.4 candidate (P14, not released):** [Native Files handoff, cold Open and strict iOS 27.3 acceptance](Docs/releases/2.12.4.md). No device pass is claimed.

**2.12.3 candidate (P13, not released):** [Native single/batch Files selection, visible outcomes, and external read-only provider acceptance](Docs/releases/2.12.3.md).

**2.12.2 candidate (P12), not a release:** [Download-inbox crash recovery, what the native URL tests verify, and remaining limits](Docs/releases/2.12.2.md).

**2.12.1 repair candidate (P11):** [What was tested, and how to distinguish certificate import from preparing a signing copy](Docs/releases/2.12.1.md).

**2.12.0 test prerelease (P10):** [Download unsigned IPA](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-696b789a2690/Feather-696b789a2690-unsigned.ipa) · [SHA256SUMS](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-696b789a2690/SHA256SUMS) · [Release notes](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-696b789a2690). Source `696b789a2690e49c1fb4a25fe2492a0f86d4656c`, 16,243,713 bytes, SHA-256 `ed4571f9534d85308fdef79182161669fcdd58efc37a3390def6e41ea7c11eff`. [Changes and limits](Docs/releases/2.12.0.md). Both the app and Live Activity extension are version 2.12.0. This is an unsigned test prerelease, not an installable App Store release.

**P10 verification (2027-01-01):** [Workflow #68](https://github.com/raycsec/Feather-performance/actions/runs/53037274324) passed portable checks, real iPhoneOS Release build, native macOS signing inputs/PKCS12 (modern and BER fixtures), production Core Data, both IMU archive round trips and packaged-model migration, then published the unsigned IPA. Independent archive inspection passed all 256 ZIP CRCs and confirmed three arm64 Mach-O binaries without code signatures. In the [Intel iOS 26.2 simulator job](https://github.com/raycsec/Feather-performance/actions/runs/53037274324/job/164242696499), the two-process Keychain, Settings/source attribution, actual Files import and process restart, receipt/seal/SQLite verification passed. Review UI interaction and both public IMU URL input cases timed out; the directory test did not run after simulator preparation failed; ActivityKit did not run after xcodebuild exceeded 2,400 seconds. ARM simulator was cancelled without steps. Overall workflow conclusion: failure, even though the device build and verified prerelease succeeded. These are separate results, not evidence that all UI paths or real-device signing, installation, background operation and Dynamic Island were verified.

The [first P10 CI attempt](https://github.com/raycsec/Feather-performance/actions/runs/53031751395) stopped before building an IPA. The [Swift Foundation compatibility check](Docs/build-evidence/p10/foundation-nul-compatibility.json) records the exact failed input category and its local fix on both toolchains.

The [second attempt](https://github.com/raycsec/Feather-performance/actions/runs/53033131077) passed that portable gate but stopped in the generic iPhoneOS build on a [certificate-sheet toolbar type error](Docs/build-evidence/p10/certificate-toolbar-compatibility.json).

![Feather](.github/landing.png)

[简体中文](README.zh-CN.md) · [Test builds](https://github.com/raycsec/Feather-performance/actions/workflows/feather-performance.yml?query=branch%3Awork%2Fperformance-background) · [Verification records](Docs/build-evidence/)

Feather manages iOS apps you own or are authorized to sign. This fork adds a shared file store for large packages, Files import and export, and job progress that distinguishes measured work from a system handoff. The main app identifier is `com.raysec.feather`; its Live Activity extension is `com.raysec.feather.activity`. These are **not** the official [upstream Feather releases](https://github.com/claration/Feather/releases).

**Maintenance.** [raycsec/Feather-performance](https://github.com/raycsec/Feather-performance/tree/work/performance-background) independently maintains its versions, fixes and prereleases. Upstream Feather is credited as the origin; it does not maintain this variant. GitHub currently retains the fork connection. Its public issue tracker is not enabled; do not file variant-specific defects against upstream.

## Get the unsigned test IPA

Start with the project’s [GitHub Releases](https://github.com/raycsec/Feather-performance/releases); select a **Pre-release** and download its IPA and `SHA256SUMS`. [Verification and publishing policy](Docs/maintenance/UNSIGNED-PRERELEASES.md). CI artifacts below remain an alternative when available.

[2.11.0 changes and verification scope](Docs/releases/2.11.0.md). Check the Releases page to see which commit was actually published; source work alone is not a release.

**2.11.0 test prerelease (P9):** [Download unsigned IPA](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-c73a2c9ae05a/Feather-c73a2c9ae05a-unsigned.ipa) · [SHA256SUMS](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-c73a2c9ae05a/SHA256SUMS) · [Release notes](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-c73a2c9ae05a). 16,203,196 bytes, SHA-256 `23e58f459ee86b1c8c3fd1a1bbc2f144ae260ae1417022c003da24a44488ed69`. [Build and platform evidence](Docs/build-evidence/p9-c73a2c9/P9-verified-build.json); real-device installation and system-share discovery are not verified.

**P9 simulator outcomes:** The Intel Settings/Files UI timed out after reaching the picker, but an independent read showed the input, sealed import receipt and database row matched; the full reopen UI was not verified. Directory preflight timed out; the two manual URL cases did not record a download job; the Activity test build timed out before observing ActivityKit. [Exact run, steps and artifact digests](Docs/build-evidence/p9-c73a2c9/terminal-simulator-observations.json).

**P8 public pre-release:** [release notes](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-43a57fcf842c) · [unsigned IPA](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-43a57fcf842c/Feather-P8-identity-review-raysec-43a57fc-unsigned.ipa) · [SHA256SUMS](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-43a57fcf842c/SHA256SUMS). Source: `43a57fc`; not a Latest or App Store release. P8 has a known direct-import incompatibility with the 4.2.4 (424) IMUNavigator STORE test package; see release notes.

P8 identity diagnostics: [device run 52980563398 at `43a57fc`](https://github.com/raycsec/Feather-performance/actions/runs/52980563398), 15,900,008 bytes — [hash and bundle verification](Docs/build-evidence/43a57fc-unsigned.json), [how to interpret an unavailable identity without assuming the device is locked](Docs/REQUIREMENTS-P8.zh-CN.md).

Verified P7 example: [device workflow 52972906280, commit `754d559`](https://github.com/raycsec/Feather-performance/actions/runs/52972906280), 15,779,962 bytes. [IPA and integrity](Docs/build-evidence/754d559-unsigned.json) · [Apple migration using the models inside that IPA](Docs/build-evidence/754d559-ipa-model-migration.json).

Verified P6 example: [run 52966695397, commit `8f8f928`](https://github.com/raycsec/Feather-performance/actions/runs/52966695397), **15,693,233 bytes**, [SHA-256 and bundle contents](Docs/build-evidence/8f8f928-unsigned.json). It includes the host and widget. Its [Apple fixture report](Docs/build-evidence/8f8f928-apple-signing-inputs.json) concerns identification and signing review, not device installation.

1. Open **Test builds** above. Select the commit you want on `work/performance-background`; verify that the **ios** job succeeded. A source update, a portable test pass or a successful compile alone does not mean an IPA was produced.
2. Under **Artifacts**, download **Feather-unsigned**. Extract the outer archive. In that directory run `shasum -a 256 -c Feather-unsigned.ipa.sha256`. The enclosed `Feather-unsigned.verification.json` identifies the source commit; compare it with the run.
3. GitHub may require sign-in, and artifacts expire. For an example of what was verified, see the [P4 device run](https://github.com/raycsec/Feather-performance/actions/runs/52947638417) and [its immutable digest and bundle report](Docs/build-evidence/e5654d2-unsigned.json). An expired artifact is not a download. This file is **unsigned**, not a tap-to-install release for an ordinary iPhone. Installation still requires Apple-authorized signing, provisioning and device eligibility.

[Upstream signing comparison: twelve identical original fixtures, measured results, known exclusions and the limits of signing without a genuine authorized developer identity](Tests/UpstreamSigningCompatibility/README.md).

## Use the app

| I want to… | In Feather |
|---|---|
| Import a certificate and profile | In Settings → Certificates, select the protected P12 and its matching provisioning profile. If a specific stage fails, note the short error code; replace either file in place. Replacing the P12 clears its prior password. No support report needs your private key or password. [Registration and format limits](Docs/P10-PROGRESS.zh-CN.md). |
| Receive a document from another app | If its document menu offers **Open in Feather**, review the archive and choose **Import**. Dismissing the offer does not import it. This is not a general Share Extension and does not sign or install anything. If Feather is not offered, use the Files picker. [Supported types and checks](Tests/SystemDocumentOpen/README.md). |
| Keep a package in the library | **Library → Import → Import from Files**. Choose an IPA, TIPA or ZIP with an app bundle. For an unpacked directory choose **App folder in Files** and select the `.app` or a parent containing exactly one `.app`. Check the displayed bundle ID before importing. |
| Sign without keeping an extra input IPA | Use **Sign from Files** for an archive, or **App folder in Files → Use once** for a directory. Keep the selected drive connected. The source is read-only. A different volume or a transport requiring a whole IPA can still require a temporary copy and sufficient free space. |
| Use a package already signed by its developer | Use the existing-signature route when offered. A signature *candidate* means evidence was found, not that the certificate is trusted, unrevoked, or valid for this device. If you need a standalone archive, export from the library. |
| See progress, errors or disk usage | Open **Settings → Tasks**, **Task diagnostics** or **Storage management**. A measured total can be shown to one decimal; an unknown total stays indeterminate. Diagnostics have an adjustable default budget of 25 MB. Clean rebuildable caches here; do not delete private library objects or signing material as a substitute for clearing cache. |

Unchanged content is shared across versions; changed files or chunks are stored separately. Signatures can change nested executables and metadata, not just one file. Export reconstructs a full IPA. Safe rebuildable caches can be visible in Files; the authoritative store, credentials and in-progress receipts are not public cache.

## What signing and background work can promise

A structurally complete unsigned target does not need a previous signature. Profile **names** do not decide coverage: review the actual App ID and requested capabilities for the main app **and every extension**. A wildcard in a profile is an allowance, not an entitlement to copy into code. The device signer cannot safely produce every combination of profiles and per-target claims. If it cannot establish the intended entitlements, use the original project and configure each target in Xcode. Do not remove a widget or drop an entitlement just to make a check pass. [Scope and verified cases](Docs/REQUIREMENTS-P6.zh-CN.md) · [Candidate safeguards for unreadable original entitlements](Docs/REQUIREMENTS-P7.zh-CN.md).

Background downloads can be handed to the system; ongoing CPU work relies on time granted by iOS. A Live Activity can present a job, not keep it executing. Force-quitting is different from the OS reclaiming a process. A transfer handed to iOS is **not** confirmation that installation succeeded. [Background behavior](Docs/BACKGROUND_EXECUTION.md) · [App/Lock Screen/Dynamic Island evidence](Docs/activity-verification/P3-P4-STATUS.zh-CN.md).

## Build, test, reproduce

The tested build setup uses macOS, Xcode 26.3 and the iPhoneOS 26.2 SDK. Choose this fork's branch, initialize its pinned submodules and let the Makefile prepare its pinned adapters:

```sh
git clone --recurse-submodules --branch work/performance-background https://github.com/raycsec/Feather-performance.git
cd Feather-performance
make SIGNING=unsigned iphoneos
python3 -B Tests/Integration/verify_ipa.py --unsigned packages/Feather-unsigned.ipa
```

[The workflow](.github/workflows/feather-performance.yml) also runs native component suites, checks the device package and runs separate simulator jobs. The [performance report](Tests/Performance4/README.zh-CN.md) measures a 90,088,211-byte synthetic input (137,367,259 logical bytes, 70 files), from fingerprinting through import, export and independent verification. Median time was 3.4990 → 1.5510 s against the early serial baseline (−55.7%). Against already-parallel P2, the first comparison was **slower** (+8.05% time); paired repeats varied. [Baseline and tail-latency comparison](Tests/Performance4/Isolation/README.zh-CN.md). These are host results, not A19 Pro measurements, signing or device installation times. Sparse 20–30 GiB tests cover size boundaries, not dense real-device throughput.

## Credits and license

Based on [Feather by Samara (claration)](https://github.com/claration/Feather), upstream source baseline [`dcd33d8`](https://github.com/claration/Feather/tree/dcd33d8483120d6c59cf20add4993e9920c39226). Credit also goes to [idevice](https://github.com/jkcoxson/idevice), [backloop.dev](https://backloop.dev/), [Vapor](https://github.com/vapor/vapor), [Zsign](https://github.com/zhlynn/zsign), [LiveContainer](https://github.com/LiveContainer/LiveContainer), [Nuke](https://github.com/kean/Nuke), [Asspp](https://github.com/Lakr233/Asspp), [plistworker](https://github.com/palera1n/plistworker) and the original contributors. See the [GPL-3.0 license](LICENSE), [component notices](ThirdPartyNotices/), [AltSourceKit](AltSourceKit/LICENSE) and [NimbleKit](NimbleKit/LICENSE). For contributions see the [contributing guide](.github/CONTRIBUTING.md).
