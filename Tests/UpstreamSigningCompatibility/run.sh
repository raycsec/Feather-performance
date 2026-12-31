#!/usr/bin/env bash
# Local, read-only source comparison. Run against checked-out Git objects; no credentials or network.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "Usage: $0 /local/Feather-upstream-repository /fresh/external/result.json" >&2; exit 2; }
UPSTREAM="$(cd "$1" && pwd -P)"
OUT="$2"
[[ "$OUT" = /* && ! -e "$OUT" && "$OUT" != "$PWD/"* ]] || { echo "An unused absolute path outside the checkout is required" >&2; exit 2; }
BASE=dcd33d8483120d6c59cf20add4993e9920c39226
Z=c4ba9da4283031c07efa03bce42c4b8602d22e73
[[ "$(git -C "$UPSTREAM" rev-parse "$BASE^{commit}")" = "$BASE" && "$(git -C "$UPSTREAM" rev-parse "$BASE:Zsign")" = "$Z" ]]
[[ "$(git rev-parse HEAD:Zsign)" = "$Z" && "$(git -C Zsign rev-parse HEAD)" = "$Z" ]]
# Source provenance for the original UI, staging and result paths. No source is executed from the remote.
for pair in 'Feather/Utilities/FR.swift:9a5334fa7d49ad988c6f7a5c81927a75885bb2e1' 'Feather/Utilities/Handlers/SigningHandler.swift:e08c5ffb4a7e61867f1ed572cad4474e0d9c5537' 'Feather/Utilities/Handlers/ZsignHandler.swift:b9dcd8f06b91af28f70593caf10793592aeff8d3'; do
    [[ "$(git -C "$UPSTREAM" rev-parse "$BASE:${pair%:*}")" = "${pair##*:}" ]]
done
umask 077; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/original" "$tmp/mod" "$tmp/input"
git -C Zsign archive "$Z" src | tar -x -C "$tmp/original"
D="$PWD/Tests/UpstreamSigningCompatibility"
common=(-std=c++17 -O1 -Wno-deprecated-declarations -ffunction-sections -fdata-sections -fno-access-control)
sys=();libs=(-lcrypto);dead=(-Wl,--gc-sections)
if [[ -n "${OPENSSL_PREFIX:-}" ]];then sys+=("-I$OPENSSL_PREFIX/include");libs=("-L$OPENSSL_PREFIX/lib" -lcrypto);fi
if [[ "$(uname -s)" == Darwin ]]; then dead=(-Wl,-dead_strip);fi
for side in original candidate; do
    src="$tmp/original/src"; extra=()
    if [[ "$side" = candidate ]];then src="$PWD/Zsign/src";extra=(-DREVIEWED_SHAPE);fi
    "${CXX:-c++}" "${common[@]}" "${sys[@]}" "${extra[@]}" -I"$src" -I"$src/common" "$D/inventory.cpp" \
        "$src"/{bundle,openssl,archo,macho,signing}.cpp "$src"/common/{fs,json,base64,log,sha,util,timer}.cpp \
        "${dead[@]}" "${libs[@]}" -o "$tmp/$side-probe"
done
metadata="$PWD/SigningReviewKit/Sources/PublicSigningMetadata"
printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$metadata" > "$tmp/mod/module.modulemap"
cc -std=gnu11 -Wall -Werror "${sys[@]}" -I"$metadata/include" -c "$metadata/metadata.c" -o "$tmp/metadata.o"
swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/Operations/JobAdmission.swift Feather/Backend/SigningReview/*.swift \
   "$D/review.swift" "$tmp/metadata.o" "${libs[@]}" -o "$tmp/review"
printf 'int main(void){return 0;}\n' > "$tmp/empty.c";printf 'int ownValue(void){return 7;}\n' > "$tmp/value.c"
if [[ "$(uname -s)" == Darwin ]]; then
 sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
 for triple in 'empty:exe' 'value:lib';do k="${triple%:*}";o="${triple#*:}";args=();[[ "$o" != lib ]] || args=(-dynamiclib -Wl,-install_name,@rpath/Kit.framework/Kit)
 xcrun --sdk iphoneos clang -isysroot "$sdk" -target arm64-apple-ios16.0 -Wl,-no_adhoc_codesign "${args[@]}" "$tmp/$k.c" -o "$tmp/$o"
 xcrun lipo "$tmp/$o" -verify_arch arm64
 done
else
 clang -target arm64-apple-ios16.0 -ffreestanding -fno-stack-protector -c "$tmp/empty.c" -o "$tmp/empty.o"
 clang -target arm64-apple-ios16.0 -ffreestanding -fno-stack-protector -c "$tmp/value.c" -o "$tmp/value.o"
 ld64.lld -arch arm64 -platform_version ios 16.0 16.0 -e _main -no_adhoc_codesign "$tmp/empty.o" -o "$tmp/exe"
 ld64.lld -arch arm64 -platform_version ios 16.0 16.0 -dylib -install_name @rpath/Kit.framework/Kit -no_adhoc_codesign "$tmp/value.o" -o "$tmp/lib"
fi
python3 -B "$D/matrix.py" "$tmp" "$OUT" "$BASE" "$Z"
