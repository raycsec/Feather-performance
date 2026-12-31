#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cflags=(-std=gnu11)
swflags=(-swift-version 5 -module-cache-path "$tmp/mod")
if [[ "$(uname -s)" == Darwin ]]; then swflags+=(-target "$(uname -m)-apple-macosx13.0"); fi
cc "${cflags[@]}" -c Feather/Utilities/SignaturePresence/FPSignaturePresence.c -o "$tmp/presence.o"
swiftc "${swflags[@]}" -import-objc-header Feather/Utilities/SignaturePresence/FPSignaturePresence.h \
  Feather/Utilities/SignaturePresence/ImportInspection.swift Feather/Backend/Diagnostics/{DiagnosticLocal,DiagnosticReason}.swift \
  Feather/Backend/Operations/JobLedger.swift SharedProgress/TaskPresentation.swift \
  Tests/ReviewedSignerDiagnostics/main.swift "$tmp/presence.o" -o "$tmp/test"
"$tmp/test" "$tmp"
# Native error originates in the real SignFolder path, not sampled from arbitrary third-party log text.
bash Scripts/prepare-performance.sh
src=Zsign/src; link=(-Wl,--gc-sections -lcrypto); flags=(-std=c++17 -O1 -ffunction-sections -fdata-sections)
if [[ "$(uname -s)" == Darwin ]]; then link=(-Wl,-dead_strip -lcrypto); fi
if [[ -n "${OPENSSL_PREFIX:-}" ]]; then flags+=("-I$OPENSSL_PREFIX/include"); link+=("-L$OPENSSL_PREFIX/lib"); fi
"${CXX:-c++}" "${flags[@]}" -I"$src" -I"$src/common" \
  Tests/ReviewedSignerDiagnostics/native.cpp "$src"/{bundle,macho,archo,signing,openssl}.cpp \
  "$src"/common/{base64,sha,json,fs,util,log,timer}.cpp "${link[@]}" -o "$tmp/native"
( cd "$tmp" && ./native "$tmp" )

# Suppress any legacy logger text / OpenSSL errors from this thread only. Never capture/redirect
# process stdout in the production app. This comparison runs on a synthetic standalone test.
"${CXX:-c++}" "${flags[@]}" -pthread -I"$src" -I"$src/common"   Tests/ReviewedSignerDiagnostics/console.cpp "$src/openssl.cpp" "$src/common/log.cpp"   "${link[@]}" -o "$tmp/console"
"$tmp/console" > "$tmp/synthetic-console" 2>&1
printf 'other-visible\nrestored-visible\n' > "$tmp/expected-console"
cmp "$tmp/expected-console" "$tmp/synthetic-console"
echo "PASS: synthetic private console and OpenSSL diagnostics absent; sibling thread and restored logging still work."
