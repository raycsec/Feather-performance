#!/usr/bin/env bash
# All named source roots are this project's verified checkout or a pristine
# comparison with its pinned earlier adapter, never executable input from apps.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"; src="$root/Zsign/src"
out=$1; opensslcpp=$2; headers=$root/SigningReviewKit/Sources/PublicSigningMetadata
mkdir -p "$out"
ccflags=(-I"$headers/include");cppflags=(-O1 -std=c++17 -ffunction-sections -fdata-sections -I"$src" -I"$src/common" -I"$headers/include")
link=(-lcrypto)
if [[ -n "${P9_LIBCRYPTO_ROOT:-}" ]];then ccflags+=("-I$P9_LIBCRYPTO_ROOT/include");cppflags+=("-I$P9_LIBCRYPTO_ROOT/include");link=("$P9_LIBCRYPTO_ROOT/libcrypto.a" -lpthread -ldl);fi
if [[ -z "${P9_FRAMEWORK:-}" && -z "${P9_LIBCRYPTO_ROOT:-}" && -n "${OPENSSL_PREFIX:-}" ]];then ccflags+=("-I$OPENSSL_PREFIX/include");cppflags+=("-I$OPENSSL_PREFIX/include");link+=("-L$OPENSSL_PREFIX/lib");fi
if [[ -n "${P9_FRAMEWORK:-}" ]];then
    ccflags+=("-I$P9_FRAMEWORK_INCLUDES" "-F$(dirname "$P9_FRAMEWORK")")
    cppflags+=("-I$P9_FRAMEWORK_INCLUDES" "-F$(dirname "$P9_FRAMEWORK")")
    link=("-F$(dirname "$P9_FRAMEWORK")" -framework OpenSSL "-Wl,-rpath,$(dirname "$P9_FRAMEWORK")")
fi
if [[ "$(uname -s)" == Darwin ]]; then link+=(-Wl,-dead_strip); else link+=(-Wl,--gc-sections);fi
cc -std=gnu11 "${ccflags[@]}" -c "$headers/metadata.c" -o "$out/metadata.o"
"${CXX:-c++}" "${cppflags[@]}" -DOSSL_PROVIDER_load=p9_donor_provider -c "$opensslcpp" -o "$out/native.o"
"${CXX:-c++}" "${cppflags[@]}" "$root/Tests/PKCS12Interop/native.cpp" "$out/native.o" "$out/metadata.o" \
    "$src"/common/{json,base64,fs,log,util}.cpp "${link[@]}" -o "$out/test"
