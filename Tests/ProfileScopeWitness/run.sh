#!/usr/bin/env bash
# No input profile or credential arguments: builds two disposable, deliberately non-Apple metadata envelopes.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$#" == 1 && "$1" = /* && ! -e "$1" && "$1" != "$PWD/"* ]] || { echo "Supply a fresh external absolute report path." >&2; exit 2; }
OUT="$1"; umask 077
tmp="$(mktemp -d)";trap 'rm -rf "$tmp"' EXIT
s="$PWD/SigningReviewKit/Sources/PublicSigningMetadata"
mkdir "$tmp/mod"
printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$s" > "$tmp/mod/module.modulemap"
cflags=();libs=(-lcrypto)
if [[ -n "${OPENSSL_PREFIX:-}" ]]; then cflags+=("-I$OPENSSL_PREFIX/include");libs=("-L$OPENSSL_PREFIX/lib" -lcrypto);fi
# The second identity is only the local CMS envelope issuer; it is NOT listed as an authorized developer.
for id in selected issuer; do
 openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/O=TEST ONLY/CN=Non-Apple synthetic $id" -keyout "$tmp/$id.key" -out "$tmp/$id.pem" 2>/dev/null
 openssl pkcs12 -export -inkey "$tmp/$id.key" -in "$tmp/$id.pem" -passout pass: -out "$tmp/$id.p12"
done
openssl x509 -in "$tmp/selected.pem" -outform DER -out "$tmp/selected.der"
printf 'int main(void){return 0;}\n' > "$tmp/inert.c"
if [[ "$(uname -s)" == Darwin ]]; then
 sdk="$(xcrun --sdk iphoneos --show-sdk-path)"; xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$sdk" -Wl,-no_adhoc_codesign "$tmp/inert.c" -o "$tmp/Own"
else
 clang -target arm64-apple-ios16.0 -ffreestanding -fno-stack-protector -c "$tmp/inert.c" -o "$tmp/inert.o"
 ld64.lld -arch arm64 -platform_version ios 16.0 16.0 -no_adhoc_codesign -e _main "$tmp/inert.o" -o "$tmp/Own"
fi
python3 -B Tests/SigningReview/verify_linked.py "$tmp/Own"
python3 -B Tests/ProfileScopeWitness/fixture.py prepare "$tmp"
for id in A B; do openssl cms -sign -binary -nodetach -in "$tmp/$id.plist" -signer "$tmp/issuer.pem" -inkey "$tmp/issuer.key" -outform DER -out "$tmp/$id.mobileprovision";done
cc -std=gnu11 -Werror -Wall "${cflags[@]}" -I"$s/include" -c "$s/metadata.c" -o "$tmp/metadata.o"
swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/Operations/JobAdmission.swift Feather/Backend/SigningReview/*.swift Tests/ProfileScopeWitness/probe.swift "$tmp/metadata.o" "${libs[@]}" -o "$tmp/witness"
"$tmp/witness" "$tmp" "$(git rev-parse HEAD)" > "$tmp/model.json"
python3 -B Tests/ProfileScopeWitness/fixture.py finish "$tmp" "$OUT"
