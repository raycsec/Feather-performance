#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sub="$root/IDeviceKitten"
patch="$root/Patches/IDeviceKitten-bounded-transfer.patch"
expected=837cf1e14d4875771dd5ee1b754a4c86215c5db3
[ "$(git -C "$sub" rev-parse HEAD)" = "$expected" ] || { echo "Initialize the pinned IDeviceKitten submodule first." >&2; exit 1; }
path=Sources/IDeviceSwift/InstallationProxy/InstallationProxy.swift
if git -C "$sub" apply --reverse --check "$patch" 2>/dev/null; then
    # Ensure the full resulting file matches our pinned postimage, not just loose hunks.
    :
else
    git -C "$sub" diff --quiet -- "$path" || { echo "Refusing to overwrite local dependency edits." >&2; exit 1; }
    git -C "$sub" apply --check "$patch"
    git -C "$sub" apply "$patch"
fi
test "$(git -C "$sub" hash-object "$path")" = 58ea3ce8d068ebba0131d394876384af16b3e372 || { echo "Unexpected staged-transfer implementation" >&2; exit 1; }

path=Sources/IDeviceSwift/Heartbeat/Heartbeat.swift
patch="$root/Patches/IDeviceKitten-private-pairing.patch"
# A verified earlier, tool-produced path resolver can be upgraded, but never arbitrary local edits.
if [ "$(git -C "$sub" hash-object "$path")" = "63ffe9da845d76e0e556728d37ebb63fd8345f93" ] && git -C "$sub" diff --cached --quiet -- "$path"; then
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/$(dirname "$path")"
    git -C "$sub" show "HEAD:$path" > "$tmp/$path"
    (cd "$tmp" && git apply --no-index "$patch")
    test "$(git -C "$sub" hash-object "$tmp/$path")" = "61527f2688a9195f4f96c3cbfdbe1c4ee89c3841"
    cp "$tmp/$path" "$sub/$path"
fi
if ! git -C "$sub" apply --reverse --check "$patch" 2>/dev/null; then
    git -C "$sub" diff --quiet -- "$path" || { echo "Refusing to overwrite local pairing edits." >&2; exit 1; }
    git -C "$sub" apply --check "$patch"
    git -C "$sub" apply "$patch"
fi
test "$(git -C "$sub" hash-object "$path")" = 61527f2688a9195f4f96c3cbfdbe1c4ee89c3841 || { echo "Unexpected pairing resolver" >&2; exit 1; }

# Fixed normal-signing resource I/O adapter (not a submodule branch update).
sub="$root/Zsign"
patch="$root/Patches/Zsign-resource-stream.patch"
expected=c4ba9da4283031c07efa03bce42c4b8602d22e73
[ "$(git -C "$sub" rev-parse HEAD)" = "$expected" ] || { echo "Initialize the pinned Zsign submodule first." >&2; exit 1; }
images='4ca04cdfefd34a6f498434e19ce9bde50bbba3e0 src/bundle.cpp
9185972489c6ba158b73b3f22cd229a50bfe9302 src/bundle.h
1191270bf8e00bcf112f6babc821759df16ba229 src/common/fs.cpp
d1dab14a67b810aa682ae3a23838cb90e2a9a0c4 src/common/fs.h
bb9b9459fa27adada9e61d3760e8615493d7bcbe src/common/sha.cpp
3b60a0fbf99e7e879b6538dd57da05f5c220cf84 src/common/sha.h
8ce9772aa1f02d648750a9302483b20ddb044fcd swift/zsign.hpp
8d830693f91d593b380037a4fc55e39d3891056d swift/zsign.mm'
check_images() {
    local mode="$1" post path want actual
    while read -r post path; do
        want="$post"
        if [ "$mode" = previous ] && [ "$path" = src/bundle.cpp ]; then want="ba3af9f3a21ddb5b456b49bc81fdc8f62e522ea5"; fi
        if [ "$mode" = before ]; then want="$(git -C "$sub" rev-parse "$expected:$path")" || return 1; fi
        actual="$(git -C "$sub" hash-object "$path")" || return 1
        [ "$actual" = "$want" ] || return 1
        git -C "$sub" diff --cached --quiet "$expected" -- "$path" || return 1
    done <<< "$images"
}
# Upgrade only a fully verified v1 postimage (same working tree AND untouched index).
if check_images previous; then
    sign_tmp=$(mktemp -d)
    # Preserve any earlier, independent dependency cleanup trap.
    (
        trap 'rm -rf "$sign_tmp"' EXIT
        git -C "$sub" archive "$expected" src swift | tar -x -C "$sign_tmp"
        (cd "$sign_tmp" && git apply --no-index "$patch")
        test "$(git -C "$sub" hash-object "$sign_tmp/src/bundle.cpp")" = "4ca04cdfefd34a6f498434e19ce9bde50bbba3e0"
        cp "$sign_tmp/src/bundle.cpp" "$sub/src/bundle.cpp"
    )
fi
if ! check_images after; then
    check_images before || { echo "Unexpected Zsign source; refusing mixed/local edits." >&2; exit 1; }
    git -C "$sub" apply --check "$patch"
    git -C "$sub" apply "$patch"
    check_images after || { echo "Unexpected Zsign resource adapter." >&2; exit 1; }
fi
