#!/bin/bash
# Run only on a disposable Apple simulator. No paired devices, provisioning, release or test backdoor.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]]
[[ "$(xcodebuild -version | sed -n '1p')" == "Xcode 26.3" ]]
[[ "$(xcrun --sdk iphonesimulator --show-sdk-version)" == 26.2* ]]
: "${FEATHER_TEST_UNSIGNED_IPA:?path to the verified device IPA for this same revision}"
: "${FEATHER_TEST_UNSIGNED_SHA256:?expected SHA-256 from the same build}"
: "${FEATHER_SIM_SPM:?set to the resolved public SwiftPM checkout directory}"
: "${FEATHER_SIM_RESULT:?set to a new .xcresult path}"
[[ "${FEATHER_SIM_RESULT}" == *.xcresult && ! -e "${FEATHER_SIM_RESULT}" ]]
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/feather-sim.XXXXXXXX")"
project="$PWD/FeatherUISmoke-$(uuidgen).xcodeproj"; device=""
cleanup() {
    if [[ -n "$device" ]]; then xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; xcrun simctl delete "$device" >/dev/null || true; fi
    rm -rf -- "$work" "$project"  # only this invocation's throwaway paths
}
trap cleanup EXIT
# Create a NEW disposable device. Never select, erase or boot an owner's existing device.
device="$(xcrun simctl create "Feather-CI-$(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-26-2)"
[[ "$device" =~ ^[0-9A-Fa-f-]{36}$ ]]
xcrun simctl boot "$device"; xcrun simctl bootstatus "$device" -b
python3 -B Tests/SimulatorUI/project.py "$project"
args=(-project "$project" -scheme FeatherSmoke -configuration Debug -destination "platform=iOS Simulator,id=$device"
      -derivedDataPath "$work/derived" -clonedSourcePackagesDirPath "$FEATHER_SIM_SPM"
      -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO)
# Standard Simulator code signing is local/ad-hoc. Never allow provisioning updates or access a development identity.
xcodebuild "${args[@]}" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build-for-testing
app="$work/derived/Build/Products/Debug-iphonesimulator/Feather.app"
[[ -d "$app/PlugIns/FeatherActivity.appex" ]]
bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
runfiles=("$work"/derived/Build/Products/*.xctestrun); [[ "${#runfiles[@]}" == 1 && -f "${runfiles[0]}" ]]
run_case() {
  local caseName="$1" method="$2" container
  # Fresh app and preferences for EVERY test; no read of another test's defaults/rows.
  xcrun simctl install "$device" "$app"
  container="$(xcrun simctl get_app_container "$device" "$bundle" data)"
  python3 -B Tests/SimulatorUI/seed.py "$caseName" "$container" "$work/$caseName.json"
  # Keep the xctestrun in the ORIGINAL Products directory: __TESTROOT__ is relative to it.
  local spec="$(dirname "${runfiles[0]}")/$caseName.xctestrun"
  python3 -B - "${runfiles[0]}" "$spec" "$work/$caseName.json" <<'PY_SPEC'
import pathlib,plistlib,sys,json
src,out,env=map(pathlib.Path,sys.argv[1:])
spec=plistlib.loads(src.read_bytes())
targets=[t for c in spec.get('TestConfigurations',[]) for t in c.get('TestTargets',[])]
if not targets: targets=[v for v in spec.values() if isinstance(v,dict)]
matched=[t for t in targets if t.get('BlueprintName')=='FeatherSmoke' or 'FeatherSmoke' in t.get('TestBundlePath','')]
if len(matched)!=1 or not matched[0].get('IsUITestBundle'):raise SystemExit("not precisely one UI test target")
matched[0].setdefault('EnvironmentVariables',{}).update(json.loads(env.read_bytes()))
out.write_bytes(plistlib.dumps(spec))
PY_SPEC
  xcodebuild test-without-building -xctestrun "$spec" -destination "platform=iOS Simulator,id=$device" \
    "-only-testing:FeatherSmoke/FeatherSmoke/$method" -parallel-testing-enabled NO \
    -test-timeouts-enabled YES -maximum-test-execution-time-allowance 450 -resultBundlePath "$work/$caseName.xcresult"
  if [[ "$caseName" == frozen ]]; then
    python3 -B Tests/SimulatorUI/seed.py verify "$container" "$work/$caseName.json"
  fi
  xcrun simctl uninstall "$device" "$bundle"
}
run_case synthetic testRealLibraryDocumentExportAndHistory
# Set and reload system language only on the fresh, throwaway simulator; never on the host.
xcrun simctl spawn "$device" defaults write NSGlobalDomain AppleLanguages -array zh-Hans en
xcrun simctl spawn "$device" defaults write NSGlobalDomain AppleLocale -string zh_CN
xcrun simctl shutdown "$device"; xcrun simctl boot "$device"; xcrun simctl bootstatus "$device" -b
xcrun simctl spawn "$device" defaults read NSGlobalDomain AppleLanguages | grep -Eq 'zh-Hans'
run_case frozen testFrozenDevicePackageInChinese
xcrun xcresulttool merge "$work/synthetic.xcresult" "$work/frozen.xcresult" --output-path "$FEATHER_SIM_RESULT"
