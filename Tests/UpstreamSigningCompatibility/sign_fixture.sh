#!/usr/bin/env bash
# Real native dependency sign call on a freshly compiled, inert fixture; no user input/identity.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "Usage: $0 /local/Feather-upstream-repository /fresh/external/report.json" >&2; exit 2; }
UPSTREAM="$(cd "$1" && pwd -P)"; OUT="$2"
[[ "$OUT" = /* && ! -e "$OUT" && "$OUT" != "$PWD/"* ]]
BASE=dcd33d8483120d6c59cf20add4993e9920c39226
Z=c4ba9da4283031c07efa03bce42c4b8602d22e73
[[ "$(git -C "$UPSTREAM" rev-parse "$BASE^{commit}")" = "$BASE" && "$(git -C "$UPSTREAM" rev-parse "$BASE:Zsign")" = "$Z" ]]
[[ "$(git rev-parse HEAD:Zsign)" = "$Z" && "$(git -C Zsign rev-parse HEAD)" = "$Z" ]]
umask 077;tmp="$(mktemp -d)";trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/original"
git -C Zsign archive "$Z" src | tar -x -C "$tmp/original"
D="$PWD/Tests/UpstreamSigningCompatibility"
common=(-std=c++17 -O1 -Wno-deprecated-declarations -ffunction-sections -fdata-sections)
sys=();libs=(-lcrypto);dead=(-Wl,--gc-sections)
if [[ -n "${OPENSSL_PREFIX:-}" ]];then sys+=("-I$OPENSSL_PREFIX/include");libs=("-L$OPENSSL_PREFIX/lib" -lcrypto);fi
if [[ "$(uname -s)" == Darwin ]]; then dead=(-Wl,-dead_strip);fi
for side in original candidate; do
    src="$tmp/original/src"; extra=()
    if [[ "$side" = candidate ]];then src="$PWD/Zsign/src";extra=(-DREVIEWED_SHAPE);fi
    "${CXX:-c++}" "${common[@]}" "${sys[@]}" "${extra[@]}" -I"$src" -I"$src/common" "$D/sign_fixture.cpp" \
         "$src"/{bundle,openssl,archo,macho,signing}.cpp "$src"/common/{fs,json,base64,log,sha,util,timer}.cpp \
         "${dead[@]}" "${libs[@]}" -o "$tmp/$side-sign"
done
printf 'int main(void){return 0;}\n' > "$tmp/inert.c"
if [[ "$(uname -s)" == Darwin ]]; then
    sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
    xcrun --sdk iphoneos clang -isysroot "$sdk" -target arm64-apple-ios16.0 -Wl,-no_adhoc_codesign,-headerpad,0x1000 "$tmp/inert.c" -o "$tmp/inert"
else
    clang -target arm64-apple-ios16.0 -ffreestanding -fno-stack-protector -c "$tmp/inert.c" -o "$tmp/inert.o"
    ld64.lld -arch arm64 -platform_version ios 16.0 16.0 -e _main -no_adhoc_codesign -headerpad 0x1000 "$tmp/inert.o" -o "$tmp/inert"
fi
python3 -B "$D/sign_fixture.py" "$tmp" "$OUT" "$BASE" "$Z"
