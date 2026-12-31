# Real Simulator UI smoke (separate from the iPhoneOS build)

Verified input, not a claim of an Apple run: the [upstream IDevice v0.1.57 release](https://github.com/jkcoxson/idevice/releases/tag/v0.1.57) XCFramework ZIP is 202,137,382 bytes; its full SHA-256 matched the project pin `40cd5c769b60d1879a96c9caa27666037f9d5321844addec40ae99727b142d10`. Its Info.plist contains `ios-arm64_x86_64-simulator/idevice-ios-sim.a`, separate from the device archive. Zsign builds from source against [OpenSSL at the project lockfile revision](https://github.com/krzyzanowskim/OpenSSL/blob/623c84da314e85363236507ca38a4bde65df21c3/Frameworks/OpenSSL.xcframework/Info.plist), also listing arm64/x86_64 simulator. Neither finding proves the app links or runs. The [standard macOS 26 runner image](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md) lists Xcode 26.3, the iOS 26.2 simulator SDK and an iPhone 17 runtime device type.

The harness creates and deletes **only a fresh simulator**. It copies the Xcode project temporarily and adds a separate UI-testing target that depends on Feather itself; no mocks, privileged launch switches, test code in the production app, keys, third-party IPAs or paired devices. It builds the real app with its Widget extension, seeds the disposable app's Documents with an invented unsigned/not-runnable app archive named `.ZIP` (content, not a trusted suffix), opens it normally with [XCUIApplication.open(_:)](https://developer.apple.com/documentation/xcuiautomation/xcuiapplication/open(_:)), and inspects what SwiftUI actually exposes:

1. In Settings → Archive & Compression, verify the two fresh defaults, select legacy IPA export **None**, select all three **New library data** policies in turn and verify the export picker did not move. Terminate and relaunch Feather; re-read compact library policy and **None** export from the actual controls. Then open the empty Library and verify its Import control. No additional screenshots or test-only setting writes.
2. Incoming document produces a real imported row and **Sign**, not “signature detected” or an iOS trust result.
3. User long-presses **Export** (never **Install** or **Sign**). It is the real shared export/install session card. Observe the share affordance after export; the terminal card must not show a numeric progress percentage.
4. Open global Tasks from Settings; actual Export history must be present.

A second independent XCTest runs on the **same fresh simulator, after uninstalling
the simulator app, rebooting in Simplified Chinese and reinstalling its unchanged
build**. Its only authentic device input is the repository’s previously audited
unsigned iPhoneOS IPA from the same source revision. It is always document data,
never installed, launched, signed, or substituted with a rebuilt simulator IPA.
The host verifies the supplied SHA-256 before and after copying it under a new
`.ZIP` name. XCTest receives its digest and metadata, opens the document, checks the
exact imported bundle, its Sign/no-Install menu and non-candidate/unknown
inspection. It opens Package Contents, checks real rows and page/back when
there are more than 64 entries (otherwise the true end boundary), restarts the
app, then checks the library again. On the same disposable input set it verifies
an explicit Chinese multiple-app rejection, that the storage scan produced a
measurement, and that a separate corrupt resource fails in the actual task
history and on-disk filtered error log with a UUID. The failing imports must
not add library rows. The test reads the real localized tabs and the operating-system version
from the diagnostics screen and compares it with the 26.2 runtime; it does not claim to test a physical device's settings panel.

After XCTest the host rehashes the unchanged input and checks the exact original
IPA digest and size, receipt checksum, actual sealed manifest and one matching SQLite row.
Both original fixture paths must remain read-only; the two frozen negative fixtures must also remain unchanged. Each named method runs in a separately created, disposable
OS simulator with its own seeded inputs and settings. An ordinary failure in one case cannot skip the other. The host produces an anonymous JSON receipt, not raw receipt contents or snapshot bytes. Individual bounded tool invocations distinguish cases that fail during install/boot/UI/verification from product successes. A pass requires both exact
non-skipped test methods and only four allow-listed PNGs are published. The screenshot artifact is separate from the unprovisioned iPhoneOS IPA. This cannot test pairing, successful iOS installation, an indeterminate *in-flight* stage on demand, system Live Activity placement, background grants or device memory. CLI/plist/Swift parse on Linux is **not** Apple execution. No screenshot or simulator success should be reported until the matching SHA has a successful Apple UI step and checked attachments.

After the pinned app packages have been resolved, on an Apple Silicon Mac with Xcode 26.3 / iOS 26.2 simulator:

```sh
export DEVELOPER_DIR=/Applications/Xcode_26.3.app/Contents/Developer
export FEATHER_SIM_SPM=/absolute/path/to/cloned-source-packages
export FEATHER_SIM_RESULT=/absolute/new/FeatherSmoke.xcresult
export FEATHER_SIM_RECEIPT=/absolute/new/Feather-system-document-open.json
export FEATHER_TEST_UNSIGNED_IPA=/path/to/verified/same-revision/Feather-unsigned.ipa
export FEATHER_TEST_UNSIGNED_SHA256='paste-the-verified-64-hex-digit-build-digest-here'
bash Tests/SimulatorUI/run.sh
python3 Tests/SimulatorUI/collect.py "$FEATHER_SIM_RESULT" /absolute/new/FeatherSmoke-screens
```

The app receives document-open via LaunchServices; this test is not a tap-through of the system Files picker. The result bundle remains local for debugging; CI publishes an anonymous case/result JSON even on ordinary failures and only allow-listed screenshots of fixtures after a pass, never a full simulator container. Neither explicit XCTest document delivery nor a successful file URL import establishes whether a Files or third-party provider menu actually discovers Feather.
