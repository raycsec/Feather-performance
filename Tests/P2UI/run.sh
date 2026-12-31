#!/bin/bash
# For standard hosted Intel only. Every writable simulator and project is created by this job.
set -euo pipefail
umask 077
: "${RUNNER_TEMP:?}" "${GITHUB_SHA:?}"
cd "$(dirname "$0")/../.."
work="$RUNNER_TEMP/feather-p2-ui"; packages="$RUNNER_TEMP/spm"
gate=(python3 -B Tests/P2UI/gate.py)
read_device() {
    IFS= read -r device <"$work/device"
    [[ "$device" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]
}
project_file() { printf '%s/FeatherUISmoke-%s.xcodeproj' "$PWD" "$device"; }
case "${1:?expected prepare, boot, compile, build, test, inspect, verify, or cleanup}" in
prepare)
    [[ "$(uname -sm)" == "Darwin x86_64" && "$RUNNER_ARCH" == X64 ]]
    [[ "$(xcodebuild -version)" == $'Xcode 26.3\nBuild version 17C529' && "$(xcrun --sdk iphonesimulator --show-sdk-version)" == 26.2 ]]
    mkdir "$work"
    "${gate[@]}" input
    bash Scripts/prepare-performance.sh
    xcodebuild -project Feather.xcodeproj -scheme Feather -resolvePackageDependencies \
        -onlyUsePackageVersionsFromResolvedFile -clonedSourcePackagesDirPath "$packages"
    "${gate[@]}" slices "$packages" "$work/slices.json"
    ;;
build)
    # Backwards-compatible entry point for the historical standalone job fragment.
    bash Tests/P2UI/run.sh boot
    exec bash Tests/P2UI/run.sh compile
    ;;
boot)
    start=$SECONDS
    echo 'P6_UI boot.start'
    xcrun simctl create "Feather-P2-$(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 \
        com.apple.CoreSimulator.SimRuntime.iOS-26-2 >"$work/device"
    read_device
    xcrun simctl boot "$device"
    xcrun simctl bootstatus "$device" -b |
        awk '/isTerminal=YES/ && match($0,/Elapsed=[0-9:]+/) {print "P6_UI boot.terminal " substr($0,RSTART,RLENGTH); fflush()}'
    echo "P6_UI boot.finished wall_seconds=$((SECONDS-start))"
    ;;
compile)
    read_device; project="$(project_file)"
    echo 'P6_UI project.generate'
    "${gate[@]}" project "$project"
    python3 -B Tests/P2UI/build_watch.py "$work/derived" xcodebuild -quiet -project "$project" -scheme FeatherSmoke -configuration Release \
        -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$work/derived" \
        -clonedSourcePackagesDirPath "$packages" -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO \
        ARCHS=x86_64 ONLY_ACTIVE_ARCH=YES DEPLOYMENT_LOCATION=NO CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build-for-testing
    echo 'P6_UI product.check'
    app="$work/derived/Build/Products/Release-iphonesimulator/Feather.app"
    for executable in "$app/Feather" "$app/Frameworks/OpenSSL.framework/OpenSSL" "$app/PlugIns/FeatherActivity.appex/FeatherActivity"; do
        xcrun lipo "$executable" -verify_arch x86_64
    done
    python3 -B - "$app/Info.plist" <<'PYINFO'
from pathlib import Path
import plistlib, sys
p = plistlib.loads(Path(sys.argv[1]).read_bytes())
if (p['CFBundleIdentifier'] != 'com.raysec.feather' or p['CFBundleSupportedPlatforms'] != ['iPhoneSimulator'] or
        p['CFBundleDisplayName'] != 'Feather' or not all(p.get(k) is True for k in ('UIFileSharingEnabled','UISupportsDocumentBrowser'))):
    raise SystemExit('P2_UI incorrect simulator app or Files capabilities')
PYINFO
    echo 'P6_UI simulator.install'
    xcrun simctl install "$device" "$app"
    active="$(xcrun simctl get_app_container "$device" com.raysec.feather data)"
    "${gate[@]}" seed "$device" "$active"
    echo 'P6_UI fixture.seeded'
    ;;
test)
    read_device
    specs=("$work"/derived/Build/Products/*.xctestrun)
    [[ "${#specs[@]}" == 1 && -f "${specs[0]}" ]]
    # Do not relay an entire framework log, xcresult attachment or an app container.
    # pipefail preserves test-without-building errors even with a filtered log.
    # Keep bounded, fixed-label breadcrumbs on the runner for an anonymous failure receipt.
    xcodebuild test-without-building -xctestrun "${specs[0]}" -destination "platform=iOS Simulator,id=$device" \
        -only-testing:FeatherSmoke/FeatherSmoke/testReleaseStorageAttributionAndPicker -parallel-testing-enabled NO \
        -test-timeouts-enabled YES -maximum-test-execution-time-allowance 540 -resultBundlePath "$work/P2.xcresult" 2>&1 |
        awk 'match($0, /P2_ROUTE (storage|attribution|picker|sourcesFirstFour|sourcesAfterRestart|reopenedActionsObserved|reopened)/) || match($0, /P2_UI_FAILURE [[:alpha:].]+/) {print substr($0,RSTART,RLENGTH); fflush()}' | tee "$work/markers"
    ;;
inspect)
    read_device
    active="$(xcrun simctl get_app_container "$device" com.raysec.feather data)"
    "${gate[@]}" inspect "$device" "$active" 2>&1 | tee "$work/audit"
    ;;
failure-report)
    "${gate[@]}" failure-report "$work" "$RUNNER_TEMP/P2-failure.json"
    ;;
verify)
    read_device
    # Installation by XCTest can relocate the container. Query simctl afresh.
    active="$(xcrun simctl get_app_container "$device" com.raysec.feather data)"
    "${gate[@]}" verify "$device" "$active" "$work/P2.xcresult" "$work/slices.json" "$RUNNER_TEMP/P2-verified.json"
    git diff --exit-code --quiet --ignore-submodules=dirty HEAD --
    ;;
cleanup)
    # Only the simulator ID from our own create on the disposable host, never "all"/"booted".
    if [[ -s "$work/device" ]]; then
        read_device
        state="$(xcrun simctl list devices --json | python3 -c 'import json,sys; print(next(d["state"] for devs in json.load(sys.stdin)["devices"].values() for d in devs if d["udid"] == sys.argv[1]))' "$device")"
        if [[ "$state" == Booted ]]; then xcrun simctl shutdown "$device"; fi
        xcrun simctl delete "$device"
    fi
    # All other private products remain on the ephemeral runner until its disposal.
    ;;
*) exit 2 ;;
esac
