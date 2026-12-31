#!/usr/bin/env bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
# No Keychain on this path, including when invoked from a Mac. Inputs are local disposable files.
python3 -B - "$t" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0,'Tests/IdentityKeychainApple')
from run import generate
d=Path(sys.argv[1]);generate(d/'host',d/'input')
PY
cdir="$PWD/SigningReviewKit/Sources/PublicSigningMetadata"
mkdir "$t/module"; printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$cdir" >"$t/module/module.modulemap"
cflags=(); links=(-lcrypto)
if [[ -n "${OPENSSL_PREFIX:-}" ]];then cflags+=("-I$OPENSSL_PREFIX/include");links+=("-L$OPENSSL_PREFIX/lib");fi
cc -std=gnu11 -Wall -Wextra -Werror "${cflags[@]}" -I"$cdir/include" -c "$cdir/metadata.c" -o "$t/pm.o"
swiftc -swift-version 5 -module-cache-path "$t/cache" -I "$t/module" Feather/Backend/Operations/JobAdmission.swift \
  Feather/Backend/SigningReview/*.swift Feather/Backend/Security/CertificateSecret.swift \
  Tests/IdentityKeychainApple/{FixtureReview,Portable}.swift "$t/pm.o" "${links[@]}" -o "$t/probe"
"$t/probe" "$t/input"

# The shipping Nimble toolbar is compiled by the independent iPhoneOS build.
# Also execute the actual presentation guard: no fake toolbar or Keychain involved.
swiftc -swift-version 5 -module-cache-path "$t/cache" -parse-as-library \
  Feather/Backend/SigningReview/IdentityImportPresentation.swift Tests/IdentityReexport/presentation.swift -o "$t/presentation"
"$t/presentation"
