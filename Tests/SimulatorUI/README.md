# Real Simulator UI smoke (separate from the iPhoneOS build)

Verified input, not a claim of an Apple run: the [upstream IDevice v0.1.57 release](https://github.com/jkcoxson/idevice/releases/tag/v0.1.57) XCFramework ZIP is 202,137,382 bytes; its full SHA-256 matched the project pin `40cd5c769b60d1879a96c9caa27666037f9d5321844addec40ae99727b142d10`. Its Info.plist contains `ios-arm64_x86_64-simulator/idevice-ios-sim.a`, separate from the device archive. Zsign builds from source against [OpenSSL at the project lockfile revision](https://github.com/krzyzanowskim/OpenSSL/blob/623c84da314e85363236507ca38a4bde65df21c3/Frameworks/OpenSSL.xcframework/Info.plist), also listing arm64/x86_64 simulator. Neither finding proves the app links or runs. The [standard macOS 26 runner image](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md) lists Xcode 26.3, the iOS 26.2 simulator SDK and an iPhone 17 runtime device type.

The harness creates and deletes **only a fresh simulator**. It copies the Xcode project temporarily and adds a separate UI-testing target that depends on Feather itself; no mocks, privileged launch switches, app-source changes, keys, external IPAs or paired devices. It builds the real app with its Widget extension, seeds the disposable app's Documents with an invented unsigned/not-runnable app archive named `.ZIP` (content, not a trusted suffix), opens it normally with [XCUIApplication.open(_:)](https://developer.apple.com/documentation/xcuiautomation/xcuiapplication/open(_:)), and inspects what SwiftUI actually exposes:

1. In Settings → Archive & Compression, verify the two fresh defaults, select legacy IPA export **None**, select all three **New library data** policies in turn and verify the export picker did not move. Terminate and relaunch Feather; re-read compact library policy and **None** export from the actual controls. Then open the empty Library and verify its Import control. No additional screenshots or test-only setting writes.
2. Incoming document produces a real imported row and **Sign**, not “signature detected” or an iOS trust result.
3. User long-presses **Export** (never **Install** or **Sign**). It is the real shared export/install session card. Observe the share affordance after export; the terminal card must not show a numeric progress percentage.
4. Open global Tasks from Settings; actual Export history must be present.

A passing run requires one executed XCTest and four named PNGs from XCTest. The screenshot artifact is separate from the unprovisioned iPhoneOS IPA. This cannot test pairing, successful iOS installation, an indeterminate *in-flight* stage on demand, system Live Activity placement, background grants or device memory. CLI/plist/Swift parse on Linux is **not** Apple execution. No screenshot or simulator success should be reported until the matching SHA has a successful Apple UI step and checked attachments.

After the pinned app packages have been resolved, on an Apple Silicon Mac with Xcode 26.3 / iOS 26.2 simulator:

```sh
export DEVELOPER_DIR=/Applications/Xcode_26.3.app/Contents/Developer
export FEATHER_SIM_SPM=/absolute/path/to/cloned-source-packages
export FEATHER_SIM_RESULT=/absolute/new/FeatherSmoke.xcresult
bash Tests/SimulatorUI/run.sh
python3 Tests/SimulatorUI/collect.py "$FEATHER_SIM_RESULT" /absolute/new/FeatherSmoke-screens
```

The app receives document-open via LaunchServices; this test is not a tap-through of the system Files picker. The result bundle remains local for debugging; CI publishes only allow-listed screenshots of fixtures after a pass, never a full simulator container.
