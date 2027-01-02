#!/usr/bin/env bash
set -euo pipefail
derived="${1:?derived data required}"
if [ "${CIRCLECI:-}" = true ]; then
    test "$CIRCLE_SHA1" = "$(git rev-parse HEAD)"
    test "$CIRCLE_BUILD_NUM" = "$P14_APPROVED_BUILD"
    base=/tmp/feather-p14-circle
else
    test "$RUNNER_ARCH" = ARM64
    base="$RUNNER_TEMP"
fi
work="$base/feather-p2-ui"
test "$derived" = "$work/derived"
test ! -e "$work"
test "$(uname -sm)" = 'Darwin arm64'
if [ "${P14_EXACT_RUNTIME:-0}" = 1 ]; then wanted=27.3; else wanted=26.2; fi
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = "$wanted"
mkdir "$work"
bash Scripts/prepare-performance.sh
xcodebuild -quiet -project Feather.xcodeproj -scheme Feather -resolvePackageDependencies \
    -onlyUsePackageVersionsFromResolvedFile -clonedSourcePackagesDirPath "$base/spm"
# This inherited check validates BOTH arm64 & x86_64 in the original pinned
# iOS Simulator frameworks; the slice name isn't evidence of its platform.
python3 -B Tests/P2UI/gate.py slices "$base/spm" "$work/slices.json"
project="$PWD/FeatherUISmoke-$(uuidgen).xcodeproj"
python3 -B Tests/P2UI/gate.py project "$project"
python3 -B Tests/P2UI/build_watch.py "$derived" xcodebuild -quiet -jobs 2 \
    -project "$project" -scheme FeatherSmoke -configuration Release \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
    -clonedSourcePackagesDirPath "$base/spm" -onlyUsePackageVersionsFromResolvedFile \
    -parallel-testing-enabled NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES DEPLOYMENT_LOCATION=NO \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build-for-testing
app="$derived/Build/Products/Release-iphonesimulator/Feather.app"
exe="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Info.plist")"
test "$exe" = 'Feather'
xcrun lipo "$app/$exe" -verify_arch arm64
