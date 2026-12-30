#!/bin/bash
# Verification checkout supplies this script; cwd is frozen product with only
# the dedicated UITest source substituted. No second iPhoneOS build or install.
set -euo pipefail
umask 077
helpers="$(cd "$(dirname "$0")" && pwd -P)"
: "${FEATHER_SIM_SPM:?}" "${FEATHER_TEST_UNSIGNED_IPA:?}" "${FEATHER_PICKER_EVIDENCE:?}"
[[ ! -e "$FEATHER_PICKER_EVIDENCE" && ! -L "$FEATHER_PICKER_EVIDENCE" && "$FEATHER_PICKER_EVIDENCE" == *.json ]]
[[ "$(git rev-parse HEAD)" == 0712d370f740d69ec30161568021c45919ff496d ]]
[[ "$(uname -s)/$(uname -m)" == Darwin/x86_64 && "$(xcodebuild -version | sed -n '1p')" == "Xcode 26.3" ]]
[[ "$(xcrun --sdk iphonesimulator --show-sdk-version)" == 26.2 ]]
cmp -s "$helpers/FeatherSmoke.swift" Tests/SimulatorUI/FeatherSmoke.swift
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/feather-native-picker.XXXXXXXX")"
project="$PWD/FeatherUISmoke-$(uuidgen).xcodeproj"; device=""
cleanup() {
    if [[ -n "$device" ]]; then xcrun simctl shutdown "$device" >/dev/null 2>&1 || :; xcrun simctl delete "$device" >/dev/null 2>&1 || :; fi
    rm -rf -- "$work" "$project"    # invocation's two freshly generated paths
}
trap cleanup EXIT
# simctl/SDK diagnostics can contain full simulator paths. The reviewer receives
# fixed phase/reason codes rather than system stderr or an entire container.
exec 2>"$work/private-errors.log"
trap 'echo "NATIVE_PICKER_HOST stageFailed"' ERR
# Time-limit individual subprocess groups and print only bounded, fixed signals.
# The raw build log and xcresult (including framework-generated attachments)
# remain temporary and are removed; they are not a deliverable.
bounded() {
 python3 -B - "$work" "$@" <<'PY'
import os,signal,sys,subprocess,time,pathlib,re
work,phase,bound,*args=sys.argv[1:]; start=time.monotonic(); path=pathlib.Path(work)/(phase+".log")
with path.open("wb") as log:
    p=subprocess.Popen(args,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
    while p.poll() is None and time.monotonic()-start<int(bound):
        try:p.wait(timeout=min(60,max(.1,int(bound)-(time.monotonic()-start))))
        except subprocess.TimeoutExpired:print("NATIVE_PICKER "+phase+" running",flush=True)
    timedOut=p.poll() is None
    if timedOut:
        os.killpg(p.pid,signal.SIGTERM)
        try:p.wait(timeout=5)
        except subprocess.TimeoutExpired:os.killpg(p.pid,signal.SIGKILL);p.wait()
        print("NATIVE_PICKER "+phase+" timeout")
if phase=="test":
    reasons={"libraryUnavailable","launchUnavailable","importMenuUnavailable","importFromFilesUnavailable","notFresh",
             "pickerNotPresented","onMyIPhoneUnavailable","featherLocationUnavailable","qaFolderUnavailable","exactFilenameUnavailable",
             "pickerDidNotDeliver","libraryRowMissing","signActionUnavailable","unexpectedInstallAction","rowNotPersistent",
             "wrongFinalRows","unclassified",*("preflightRejected."+x for x in ["notReadable","damaged","notAppArchive","ambiguous","limited","unknown","other"])}
    seen=set()
    with path.open(errors="replace") as f:
        for line in f:
            m=re.search(r"NATIVE_PICKER_FAILURE (small|device)\.([a-zA-Z.]+)",line)
            if m and m.group(2) in reasons:seen.add("NATIVE_PICKER_FAILURE "+m.group(1)+"."+m.group(2))
            for signalName in ("smallReopened","bothReopened"):
                if "NATIVE_PICKER_BOUNDARY "+signalName in line:seen.add("NATIVE_PICKER_BOUNDARY "+signalName)
    for signalName in sorted(seen):print(signalName)
print("NATIVE_PICKER "+phase+(" ok" if not p.returncode else " failed"))
raise SystemExit(124 if timedOut else 0 if not p.returncode else 1)
PY
}
device="$(xcrun simctl create "Feather-NativePicker-$(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 com.apple.CoreSimulator.SimRuntime.iOS-26-2)"
[[ "$device" =~ ^[0-9A-Fa-f-]{36}$ ]]
xcrun simctl boot "$device" >/dev/null
bounded boot 420 xcrun simctl bootstatus "$device" -b
python3 -B Tests/SimulatorUI/project.py "$project"
args=(-project "$project" -scheme FeatherSmoke -configuration Debug -destination "platform=iOS Simulator,id=$device"
      -derivedDataPath "$work/derived" -clonedSourcePackagesDirPath "$FEATHER_SIM_SPM"
      -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO)
bounded build 2700 xcodebuild "${args[@]}" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build-for-testing
app="$work/derived/Build/Products/Debug-iphonesimulator/Feather.app"
[[ -d "$app/PlugIns/FeatherActivity.appex" ]]
bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"; [[ "$bundle" == thewonderofyou.Feather ]]
python3 -B - "$app/Info.plist" <<'PY'
import sys,plistlib
with open(sys.argv[1],'rb') as f:p=plistlib.load(f)
if not all(p.get(k) is True for k in ('UIFileSharingEnabled','UISupportsDocumentBrowser')): raise SystemExit("NATIVE_PICKER_HOST buildCapabilitiesMissing")
PY
xcrun simctl install "$device" "$app"
before="$(xcrun simctl get_app_container "$device" "$bundle" data)"
python3 -B "$helpers/picker-fixtures.py" prepare "$device" "$before" "$FEATHER_TEST_UNSIGNED_IPA"
spec=("$work"/derived/Build/Products/*.xctestrun); [[ "${#spec[@]}" == 1 && -f "${spec[0]}" ]]
rc=0
bounded test 660 xcodebuild test-without-building -xctestrun "${spec[0]}" -destination "platform=iOS Simulator,id=$device" \
 -only-testing:FeatherSmoke/FeatherSmoke/testNativeFilesPickerImportsBoth -parallel-testing-enabled NO \
 -test-timeouts-enabled YES -maximum-test-execution-time-allowance 400 -resultBundlePath "$work/Picker.xcresult" || rc=$?
if ! active="$(xcrun simctl get_app_container "$device" "$bundle" data)"; then echo "NATIVE_PICKER_HOST activeContainerUnavailable"; exit 1; fi
if [[ "$before" == "$active" ]]; then echo "NATIVE_PICKER_HOST sameActiveContainer"; else echo "NATIVE_PICKER_HOST movedActiveContainer"; fi
if (( rc != 0 )); then
    python3 -B "$helpers/picker-fixtures.py" inspect "$device" "$active" || :
    exit "$rc"
fi
python3 -B "$helpers/picker-fixtures.py" verify "$device" "$active" "$work/Picker.xcresult" "$FEATHER_PICKER_EVIDENCE"
