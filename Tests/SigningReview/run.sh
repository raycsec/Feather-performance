#!/usr/bin/env bash
# No credentials from the machine: create disposable local fixtures, discard all keys.
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
src="$PWD/SigningReviewKit/Sources/PublicSigningMetadata"
mkdir -p "$tmp/mod"
printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$src" > "$tmp/mod/module.modulemap"
flags=(); link=(-lcrypto)
if [[ -n "${OPENSSL_PREFIX:-}" ]]; then flags+=("-I$OPENSSL_PREFIX/include"); link+=("-L$OPENSSL_PREFIX/lib"); fi
cc -std=gnu11 -Werror -Wall -Wextra "${flags[@]}" -I"$src/include" -c "$src/metadata.c" -o "$tmp/pm.o"
for id in Selected Other; do
    openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/O=Local Test Only/CN=Fixture $id" \
       -keyout "$tmp/$id.key" -out "$tmp/$id.pem" 2>/dev/null
    openssl x509 -in "$tmp/$id.pem" -outform DER -out "$tmp/$id.der"
done
openssl x509 -in "$tmp/Selected.pem" -pubkey -noout > "$tmp/pub.pem"
openssl pkey -pubin -in "$tmp/pub.pem" -outform DER -out "$tmp/pub.der"
openssl pkcs12 -export -inkey "$tmp/Selected.key" -in "$tmp/Selected.pem" -passout pass: -out "$tmp/local.p12"
openssl pkcs12 -export -inkey "$tmp/Other.key" -in "$tmp/Other.pem" -passout pass: -out "$tmp/other.p12"
python3 Tests/SigningReview/fixtures.py "$tmp"
for f in live expired mismatch; do
    openssl cms -sign -binary -nodetach -in "$tmp/$f.plist" -signer "$tmp/Other.pem" -inkey "$tmp/Other.key" -outform DER -out "$tmp/$f.mobileprovision"
done
native=Zsign/src
dead=(-Wl,--gc-sections); if [[ "$(uname -s)" == Darwin ]]; then dead=(-Wl,-dead_strip); fi
"${CXX:-c++}" -std=c++17 -O1 -ffunction-sections -fdata-sections -I"$native" -I"$native/common" "${flags[@]}" \
    Tests/SigningReview/loaded_asset.cpp "$native/openssl.cpp" "$native"/common/{json,base64,fs,log,util}.cpp "${dead[@]}" "${link[@]}" -o "$tmp/asset"
"$tmp/asset" "$tmp"
swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/Operations/JobAdmission.swift Feather/Backend/SigningReview/*.swift Tests/SigningReview/{ConcurrentReview,main}.swift "$tmp/pm.o" "${link[@]}" -o "$tmp/test"
"$tmp/test" "$tmp"
