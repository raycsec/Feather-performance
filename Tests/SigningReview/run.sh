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
# Password-protected, chain-bearing, certificate-only, empty-password and
# wrong-input controls. These keys exist only in this private temporary tree.
openssl req -new -key "$tmp/Selected.key" -subj "/CN=Fixture Leaf" -out "$tmp/chain.csr"
openssl x509 -req -in "$tmp/chain.csr" -CA "$tmp/Other.pem" -CAkey "$tmp/Other.key" -set_serial 4242 -days 2 -sha256 -out "$tmp/chain.pem" 2>/dev/null
openssl x509 -in "$tmp/chain.pem" -outform DER -out "$tmp/chain.der"
openssl pkcs12 -export -inkey "$tmp/Selected.key" -in "$tmp/chain.pem" -certfile "$tmp/Other.pem" -passout pass:fixture-known-value -out "$tmp/chain.p12"
openssl pkcs12 -export -nokeys -in "$tmp/chain.pem" -passout pass:fixture-known-value -out "$tmp/leaf-only.p12"
# In its OWN short-lived process this negative control further RESTRICTS the
# OpenSSL selection. The normal recognizer must report the unavailable format
# without resetting the policy, loading an extra provider, or trying another password.
cc -std=gnu11 -Wall -Wextra -Werror "${flags[@]}" -I"$src/include" Tests/SigningReview/policy_refusal.c "$tmp/pm.o" "${link[@]}" -o "$tmp/policy"
"$tmp/policy" "$tmp/chain.p12"
python3 Tests/SigningReview/fixtures.py "$tmp"
for f in live expired mismatch all scoped main-only scoped-other bad-prefix bad-pattern minimum chain-match chain-ca-only chain-bad-list; do
    openssl cms -sign -binary -nodetach -in "$tmp/$f.plist" -signer "$tmp/Other.pem" -inkey "$tmp/Other.key" -outform DER -out "$tmp/$f.mobileprovision"
done
# Independent production toolchain output, not an installed or downloaded package.
printf 'int main(void){return 0;}\n' > "$tmp/own.c"
if [[ "$(uname -s)" == Darwin ]]; then
    # Match the already exercised Tests/Integration/mac_ipa.py SDK link recipe:
    # Darwin dynamic executables must link libSystem; this is not a freestanding kernel.
    sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
    xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$sdk" \
        -Wl,-no_adhoc_codesign "$tmp/own.c" -o "$tmp/Linked"
    xcrun lipo "$tmp/Linked" -verify_arch arm64
    xcrun otool -L "$tmp/Linked" >"$tmp/linked-deps.txt"
    grep -E '/usr/lib/libSystem(\.[A-Za-z0-9]+)?\.dylib[[:space:]]' "$tmp/linked-deps.txt" >/dev/null
elif command -v clang >/dev/null && command -v ld64.lld >/dev/null; then
    clang -target arm64-apple-ios16.0 -ffreestanding -fno-stack-protector -c "$tmp/own.c" -o "$tmp/own.o"
    ld64.lld -arch arm64 -platform_version ios 16.0 16.0 -e _main -no_adhoc_codesign "$tmp/own.o" -o "$tmp/Linked"
else
    echo 'Linked arm64 specimen unavailable on this host. Darwin gate requires Xcode; header fixtures still run.'
fi
if [[ -f "$tmp/Linked" ]]; then python3 -B Tests/SigningReview/verify_linked.py "$tmp/Linked"; fi
native=Zsign/src
dead=(-Wl,--gc-sections); if [[ "$(uname -s)" == Darwin ]]; then dead=(-Wl,-dead_strip); fi
"${CXX:-c++}" -std=c++17 -O1 -ffunction-sections -fdata-sections -I"$native" -I"$native/common" "${flags[@]}" \
    Tests/SigningReview/loaded_asset.cpp "$native/openssl.cpp" "$native"/common/{json,base64,fs,log,util}.cpp "${dead[@]}" "${link[@]}" -o "$tmp/asset"
"$tmp/asset" "$tmp"
swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/Operations/JobAdmission.swift Feather/Backend/SigningReview/*.swift Tests/SigningReview/{ConcurrentReview,ControllerRecovery,FreshFileFixtures,ProfileMatrix,IdentityProblems,main}.swift "$tmp/pm.o" "${link[@]}" -o "$tmp/test"
"$tmp/test" "$tmp"
# P7: live Apple reference inputs are mandatory on Darwin, never replaced by portable stand-ins.
# An optional local Linux run exercises the same consumer with explicitly labelled existing controls.
if [[ "$(uname -s)" == Darwin || "${FEATHER_P7_PORTABLE_CONSENT:-0}" == 1 ]]; then
    mode=apple-tools; [[ "$(uname -s)" == Darwin ]] || mode=non-apple-controls
    swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/Operations/JobAdmission.swift \
        Feather/Backend/SigningReview/*.swift Tests/SigningAppleConsent/probe.swift "$tmp/pm.o" "${link[@]}" -o "$tmp/p7-consent-probe"
    python3 -B Tests/SigningAppleConsent/control.py "$tmp" "$mode"
fi
