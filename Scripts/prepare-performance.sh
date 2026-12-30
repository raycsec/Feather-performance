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
