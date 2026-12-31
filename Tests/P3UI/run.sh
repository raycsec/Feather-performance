#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
: "${RUNNER_TEMP:?}" "${GITHUB_SHA:?}"
p2="$RUNNER_TEMP/feather-p2-ui"; work="$RUNNER_TEMP/feather-p3-directory"
read_id() {
    IFS= read -r id < "$1"
    [[ "$id" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]
}
app="$p2/derived/Build/Products/Release-iphonesimulator/Feather.app"
gate=(python3 -B Tests/P3UI/gate.py)
case "${1:?stage}" in
prepare)
    # The completed P2 step's products and throwaway project, never checked-in sources.
    read_id "$p2/device"; project="$PWD/FeatherUISmoke-$id.xcodeproj"
    [[ -d "$project" && -d "$app/PlugIns/FeatherActivity.appex" && -f "$project/P2Case.swift" ]]
    mkdir "$work"
    python3 -B Tests/P2UI/gate.py input
    xcrun simctl create "Feather-P3-$(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-17 \
        com.apple.CoreSimulator.SimRuntime.iOS-26-2 > "$work/device"
    read_id "$work/device"
    xcrun simctl boot "$id"; xcrun simctl bootstatus "$id" -b
    # After P2 verification has finished, extend just the TEST source. A second incremental
    # build-for-testing reuses P2's one dependency/host build and original derived path.
    # Require the complete app file/symlink inventory to be byte-identical after it.
    python3 -B Tests/P3UI/product.py "$app" >"$work/before"
    cat Tests/P3UI/P3Case.swift >> "$project/P2Case.swift"
    xcodebuild -quiet -project "$project" -scheme FeatherSmoke -configuration Release \
        -destination "platform=iOS Simulator,id=$id" -derivedDataPath "$p2/derived" \
        -clonedSourcePackagesDirPath "$RUNNER_TEMP/spm" -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO \
        ARCHS=x86_64 ONLY_ACTIVE_ARCH=YES DEPLOYMENT_LOCATION=NO CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build-for-testing
    python3 -B Tests/P3UI/product.py "$app" >"$work/after"; cmp "$work/before" "$work/after"
    "${gate[@]}" compile "$work"
    xcrun simctl install "$id" "$app"
    xcrun simctl install "$id" "$work/Shelf.app"
    xcrun simctl launch "$id" org.example.feather.ui.shelf >/dev/null
    xcrun simctl terminate "$id" org.example.feather.ui.shelf
    shelf="$(xcrun simctl get_app_container "$id" org.example.feather.ui.shelf data)"
    "${gate[@]}" seed "$id" "$work" "$shelf"
    ;;
test)
    read_id "$work/device"; specs=("$p2"/derived/Build/Products/*.xctestrun)
    [[ "${#specs[@]}" == 1 && -f "${specs[0]}" ]]
    xcodebuild test-without-building -xctestrun "${specs[0]}" -destination "platform=iOS Simulator,id=$id" \
        -only-testing:FeatherSmoke/FeatherSmoke/testP3DirectoryPreflightAndPersistentImport -parallel-testing-enabled NO \
        -test-timeouts-enabled YES -maximum-test-execution-time-allowance 660 -resultBundlePath "$work/P3.xcresult" 2>&1 |
        awk 'match($0,/P3_ROUTE (preflight|persistent|directoryReopened|parentAddressed|parentAndLandmarkConfirmed|confirmedParentSelected|exactPackageSelected|exactPackageInspected)/) || match($0,/P3_UI_FAILURE [[:alpha:].]+/) {print substr($0,RSTART,RLENGTH);fflush()}'
    ;;
verify)
    read_id "$work/device"; shelf="$(xcrun simctl get_app_container "$id" org.example.feather.ui.shelf data)"
    aut="$(xcrun simctl get_app_container "$id" com.raysec.feather data)"
    "${gate[@]}" verify "$id" "$work" "$shelf" "$aut"
    git diff --exit-code --quiet --ignore-submodules=dirty HEAD --
    ;;
cleanup)
    if [[ -s "$work/device" ]]; then
        read_id "$work/device"
        state="$(xcrun simctl list devices --json | python3 -c 'import json,sys; print(next(d["state"] for devs in json.load(sys.stdin)["devices"].values() for d in devs if d["udid"] == sys.argv[1]))' "$id")"
        if [[ "$state" == Booted ]]; then xcrun simctl shutdown "$id"; fi
        xcrun simctl delete "$id"
    fi
    ;;
*) exit 2 ;;
esac
