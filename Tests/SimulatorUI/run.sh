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
: "${FEATHER_SIM_RECEIPT:?set to a new anonymous JSON result path}"
[[ ! -e "$FEATHER_SIM_RECEIPT" ]]
[[ "${FEATHER_SIM_RESULT}" == *.xcresult && ! -e "${FEATHER_SIM_RESULT}" ]]
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/feather-sim.XXXXXXXX")"
project="$PWD/FeatherUISmoke-$(uuidgen).xcodeproj"; device=""
bounded() { python3 -B Tests/SimulatorUI/bounded.py "$@"; }
cleanup() {
    if [[ -n "$device" ]]; then bounded 60 xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; bounded 60 xcrun simctl delete "$device" >/dev/null || true; fi
    if [[ ! -e "$FEATHER_SIM_RECEIPT" ]]; then
      python3 -B - "$FEATHER_SIM_RECEIPT" <<'PY_BUILD_FAILURE'
import json,os,sys
with open(sys.argv[1],"x") as f:
    json.dump({"schema":1,"source":os.getenv("GITHUB_SHA"),"run":os.getenv("GITHUB_RUN_ID"),"outcome":"failed","stage":"build-or-incomplete-run","physicalDevice":False,"systemMenuDiscoveryTested":False},f)
PY_BUILD_FAILURE
    fi
    rm -rf -- "$work" "$project"  # only this invocation's throwaway paths
}
trap cleanup EXIT
# Create a NEW disposable device. Never select, erase or boot an owner's existing device.
device="$(bounded 60 xcrun simctl create "Feather-CI-$(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-26-2)"
[[ "$device" =~ ^[0-9A-Fa-f-]{36}$ ]]
python3 -B Tests/SimulatorUI/project.py "$project"
args=(-project "$project" -scheme FeatherSmoke -configuration Debug -destination "platform=iOS Simulator,id=$device"
      -derivedDataPath "$work/derived" -clonedSourcePackagesDirPath "$FEATHER_SIM_SPM"
      -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO)
# Standard Simulator code signing is local/ad-hoc. Never allow provisioning updates or access a development identity.
bounded 2700 xcodebuild "${args[@]}" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build-for-testing
app="$work/derived/Build/Products/Debug-iphonesimulator/Feather.app"
[[ -d "$app/PlugIns/FeatherActivity.appex" ]]
bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
runfiles=("$work"/derived/Build/Products/*.xctestrun); [[ "${#runfiles[@]}" == 1 && -f "${runfiles[0]}" ]]
# Drop the never-booted build destination before running the two independent cases.
bounded 60 xcrun simctl delete "$device"
device=""
run_case() {
  local caseName="$1" method="$2" container device
  # A fresh OS container, not simply an uninstall, for each language and case.
  echo create > "$work/$caseName.stage"
  device="$(bounded 60 xcrun simctl create "Feather-CI-$caseName-$(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-26-2)"
  [[ "$device" =~ ^[0-9A-Fa-f-]{36}$ ]]
  printf '%s\n' "$device" > "$work/$caseName.device"
  echo boot > "$work/$caseName.stage"
  bounded 60 xcrun simctl boot "$device"; bounded 420 xcrun simctl bootstatus "$device" -b
  if [[ "$caseName" == frozen ]]; then
    echo localize > "$work/$caseName.stage"
    bounded 30 xcrun simctl spawn "$device" defaults write NSGlobalDomain AppleLanguages -array zh-Hans en
    bounded 30 xcrun simctl spawn "$device" defaults write NSGlobalDomain AppleLocale -string zh_CN
    bounded 60 xcrun simctl shutdown "$device"; bounded 60 xcrun simctl boot "$device"; bounded 420 xcrun simctl bootstatus "$device" -b
    bounded 30 xcrun simctl spawn "$device" defaults read NSGlobalDomain AppleLanguages | grep -Eq 'zh-Hans'
  fi
  echo install > "$work/$caseName.stage"
  bounded 180 xcrun simctl install "$device" "$app"
  container="$(bounded 30 xcrun simctl get_app_container "$device" "$bundle" data)"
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
  echo ui > "$work/$caseName.stage"
  bounded 540 xcodebuild test-without-building -xctestrun "$spec" -destination "platform=iOS Simulator,id=$device" \
    "-only-testing:FeatherSmoke/FeatherSmoke/$method" -parallel-testing-enabled NO \
    -test-timeouts-enabled YES -maximum-test-execution-time-allowance 450 -resultBundlePath "$work/$caseName.xcresult"
  echo verify > "$work/$caseName.stage"
  python3 -B Tests/SimulatorUI/case_result.py "$caseName" "$work/$caseName.xcresult"
  # Query the current UID rather than assuming XCTest kept the initial container.
  container="$(bounded 30 xcrun simctl get_app_container "$device" "$bundle" data)"
  python3 -B Tests/SimulatorUI/seed.py verify "$container" "$work/$caseName.json" > "$work/$caseName.facts"
  echo passed > "$work/$caseName.stage"
}
status=0
for caseName in synthetic frozen; do
  method=testRealLibraryDocumentExportAndHistory
  [[ "$caseName" != frozen ]] || method=testFrozenDevicePackageInChinese
  # An ordinary failure must not skip the next case. Each subprocess retains errexit.
  set +e
  (trap - EXIT; set -e; run_case "$caseName" "$method")
  rc=$?
  set -e
  if [[ -s "$work/$caseName.device" ]]; then
    IFS= read -r device < "$work/$caseName.device"
    [[ "$device" =~ ^[0-9A-Fa-f-]{36}$ ]]
    bounded 60 xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    if ! bounded 60 xcrun simctl delete "$device" >/dev/null; then
      echo cleanup > "$work/$caseName.stage"; rc=1
    fi
    device=""
  fi
  if [[ "$rc" != 0 ]]; then status=1; fi
done
# All user inputs are CI-owned synthetic fixtures or the public verified same-run IPA.
# No system menu discovery, profile, physical device, or signer is exercised.
python3 -B - "$work" "$FEATHER_SIM_RECEIPT" <<'PY_RESULT'
import json,os,pathlib,sys
work,dest=map(pathlib.Path,sys.argv[1:])
receipt={"schema":1,"source":os.getenv("GITHUB_SHA"),"run":os.getenv("GITHUB_RUN_ID"),"scope":"XCTest direct native document URL delivery; not Files provider menu discovery","physicalDevice":False,"signingOrInstallationExercised":False,"cases":{}}
for name in ("synthetic","frozen"):
    stage=(work/(name+".stage")).read_text().strip()
    assert stage in {"create","boot","localize","install","ui","verify","passed","cleanup"}
    fact={"stage":stage,"outcome":"passed" if stage=="passed" else "failed"}
    if stage=="passed":fact["storage"]=json.loads((work/(name+".facts")).read_text())
    receipt["cases"][name]=fact
with dest.open("x") as f:json.dump(receipt,f,indent=2,sort_keys=True);f.write("\n")
PY_RESULT
[[ "$status" == 0 ]]
bounded 90 xcrun xcresulttool merge "$work/synthetic.xcresult" "$work/frozen.xcresult" --output-path "$FEATHER_SIM_RESULT"
