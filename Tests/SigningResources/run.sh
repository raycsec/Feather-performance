#!/usr/bin/env bash
# Ubuntu: c++, libssl-dev, python3. Darwin may set OPENSSL_PREFIX.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sub="$PWD/Zsign"
pin=c4ba9da4283031c07efa03bce42c4b8602d22e73
test "$(git -C "$sub" rev-parse HEAD)" = "$pin"
git -C "$sub" apply --reverse --check "$PWD/Patches/Zsign-resource-stream.patch"
mkdir "$tmp/baseline"
git -C "$sub" archive "$pin" src | tar -x -C "$tmp/baseline"
link=(-Wl,--gc-sections)
flags=(-std=c++17 -O2 -ffunction-sections -fdata-sections -fno-access-control)
if [[ "$(uname -s)" == Darwin ]]; then link=(-Wl,-dead_strip); fi
if [[ -n "${OPENSSL_PREFIX:-}" ]]; then flags+=("-I$OPENSSL_PREFIX/include"); link+=("-L$OPENSSL_PREFIX/lib"); fi
compile() {
    local src="$1" out="$2"; shift 2
    "${CXX:-c++}" "${flags[@]}" "$@" "-I$src" "-I$src/common" \
        Tests/SigningResources/probe.cpp "$src/bundle.cpp" \
        "$src"/common/{base64,sha,json,fs,util,log}.cpp "${link[@]}" -lcrypto -o "$out"
}
compile "$sub/src" "$tmp/probe" &
pid=$!
compile "$tmp/baseline/src" "$tmp/old" -DBASELINE
wait "$pid"
python3 Tests/SigningResources/test_resources.py "$tmp/probe" "$tmp/old" "$@"
