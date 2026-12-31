#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
bash Scripts/prepare-performance.sh
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src="$PWD/Zsign/src"
flags=(-std=c++17 -O1 -Wno-deprecated-declarations -ffunction-sections -fdata-sections -fno-access-control "-I$src" "-I$src/common")
link=(-Wl,--gc-sections)
if [[ "$(uname -s)" == Darwin ]]; then link=(-Wl,-dead_strip); fi
if [[ -n "${OPENSSL_PREFIX:-}" ]]; then flags+=("-I$OPENSSL_PREFIX/include"); link+=("-L$OPENSSL_PREFIX/lib"); fi
"${CXX:-c++}" "${flags[@]}" Tests/ReviewedProfilePackaging/probe.cpp \
    "$src"/{bundle,openssl,macho,archo,signing}.cpp "$src"/common/{sha,json,fs,log,base64,util,timer}.cpp \
    "${link[@]}" -lcrypto -o "$tmp/probe"
python3 -B Tests/ReviewedProfilePackaging/test.py "$tmp/probe"
