#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
cd "$root"
[[ "$(git -C Zsign rev-parse HEAD)" == c4ba9da4283031c07efa03bce42c4b8602d22e73 ]]
umask 077; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
incs=();link=(-lcrypto);swflags=();swlink=(-lcrypto);nativeArgs=()
if [[ "$(uname -s)" == Darwin ]]; then
    [[ $# == 1 ]] || { echo 'Supply the Xcode-resolved OpenSSL.xcframework.' >&2; exit 2; }
    fw="$(python3 -B Tests/PKCS12Interop/select_framework.py "$1")"
    mkdir "$tmp/headers"; ln -s "$fw/Headers" "$tmp/headers/openssl"
    incs=("-I$tmp/headers" "-F$(dirname "$fw")")
    link=("-F$(dirname "$fw")" -framework OpenSSL "-Wl,-rpath,$(dirname "$fw")")
    swflags=("-F$(dirname "$fw")"); swlink=(-framework OpenSSL -Xlinker -rpath -Xlinker "$(dirname "$fw")")
    nativeArgs=("$fw/OpenSSL")
else
    [[ $# == 0 && "$(uname -s)" == Linux ]]
fi
D="$root/Tests/LegacyCertificateSafe"; base="$root/SigningReviewKit/Sources/PublicSigningMetadata"; src="$root/Zsign/src"
mkdir "$tmp/mod" "$tmp/disposable"
printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$base" > "$tmp/mod/module.modulemap"
cc -std=gnu11 -Wall -Werror "${incs[@]}" -I"$base/include" -c "$base/metadata.c" -o "$tmp/metadata.o"
"${CXX:-c++}" -std=c++17 -O1 -I"$src" -I"$src/common" "${incs[@]}" "$D/native.cpp" "$src/openssl.cpp" \
    "$src"/common/{json,base64,fs,log,util}.cpp "${link[@]}" -o "$tmp/native"
swiftc -swift-version 5 -module-cache-path "$tmp/cache" -I "$tmp/mod" "${swflags[@]}" Feather/Backend/Operations/JobAdmission.swift \
    Feather/Backend/Security/PrivateMaterialStore.swift Feather/Backend/SigningReview/*.swift Feather/Utilities/AnyCodable.swift \
    Feather/Utilities/CertificateReader/{CertificateReader,Models/CertificateModel}.swift "$D/reopen.swift" "$tmp/metadata.o" "${swlink[@]}" -o "$tmp/reopen"
if [[ "$(uname -s)" == Darwin ]]; then
    for exe in "$tmp/reopen" "$tmp/native"; do
        deps="$(otool -L "$exe")"; [[ "$deps" == *'OpenSSL.framework/'* && "$deps" != *libcrypto.* ]]
    done
fi
cd "$tmp/disposable"; python3 -B "$D/fixtures.py"; "$tmp/native" "${nativeArgs[@]}"; "$tmp/reopen"
