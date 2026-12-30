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
python3 Tests/SigningReview/fixtures.py "$tmp"
for f in live expired mismatch; do
    openssl cms -sign -binary -nodetach -in "$tmp/$f.plist" -signer "$tmp/Other.pem" -inkey "$tmp/Other.key" -outform DER -out "$tmp/$f.mobileprovision"
done
swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/SigningReview/*.swift Tests/SigningReview/main.swift "$tmp/pm.o" "${link[@]}" -o "$tmp/test"
"$tmp/test" "$tmp"
