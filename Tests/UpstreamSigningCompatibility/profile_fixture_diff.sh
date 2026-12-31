#!/usr/bin/env bash
# Exact upstream parser source with Linux-only import module stubs (no behavioral substitution).
# The generated test profile/PFX files are shared by both readers and never leave the temp directory.
set -euo pipefail
[[ "$(uname -s)" = Linux ]] || { echo "Linux-only parser-source comparison; iOS execution requires an independent native gate" >&2; exit 2; }
cd "$(dirname "$0")/../.."
[[ $# == 2 ]] || { echo "Usage: $0 /local/Feather-upstream-repository /fresh/external/report.json" >&2;exit 2; }
UPSTREAM="$(cd "$1" && pwd -P)"; OUT="$2"
[[ "$OUT" = /* && ! -e "$OUT" && "$OUT" != "$PWD/"* ]]
BASE=dcd33d8483120d6c59cf20add4993e9920c39226
[[ "$(git -C "$UPSTREAM" rev-parse "$BASE^{commit}")" = "$BASE" ]]
umask 077;tmp="$(mktemp -d)";trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/original" "$tmp/mod"
for rel in Feather/Utilities/CertificateReader/CertificateReader.swift Feather/Utilities/CertificateReader/Models/CertificateModel.swift Feather/Utilities/AnyCodable.swift;do
    git -C "$UPSTREAM" show "$BASE:$rel" > "$tmp/original/$(basename "$rel")"
done
# Original imports UIKit to access NSObject/Foundation; re-export Foundation
# and replace logging only. Do not change a line of the original parser/model.
printf '@_exported import Foundation\n' > "$tmp/UIKit.swift"
printf 'public enum Logger { public static let misc = Logger.self; public static func error(_ message:String) {} }\n' > "$tmp/OSLog.swift"
swiftc -emit-module -emit-object -parse-as-library -module-name UIKit "$tmp/UIKit.swift" -emit-module-path "$tmp/mod/UIKit.swiftmodule" -o "$tmp/UIKit.o"
swiftc -emit-module -emit-object -parse-as-library -module-name OSLog "$tmp/OSLog.swift" -emit-module-path "$tmp/mod/OSLog.swiftmodule" -o "$tmp/OSLog.o"
swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" "$tmp/original/"*.swift Tests/UpstreamSigningCompatibility/profile_fixture_stock.swift "$tmp/UIKit.o" "$tmp/OSLog.o" -o "$tmp/stock"
python3 -B Tests/PKCS12Interop/fixtures.py "$tmp/inputs"
# Same existing production P10 private-store/registration validation.
base=SigningReviewKit/Sources/PublicSigningMetadata
printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$PWD/$base" > "$tmp/mod/module.modulemap"
ccflags=(); link=(-lcrypto)
if [[ -n "${OPENSSL_PREFIX:-}" ]];then ccflags+=("-I$OPENSSL_PREFIX/include"); link=("-L$OPENSSL_PREFIX/lib" -lcrypto); fi
cc -std=gnu11 -I"$base/include" "${ccflags[@]}" -c "$base/metadata.c" -o "$tmp/metadata.o"
swiftc -swift-version 5 -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/Operations/JobAdmission.swift Feather/Backend/Security/PrivateMaterialStore.swift Feather/Backend/SigningReview/*.swift Feather/Utilities/AnyCodable.swift Feather/Utilities/CertificateReader/{CertificateReader,Models/CertificateModel}.swift Tests/UpstreamSigningCompatibility/profile_fixture_current.swift "$tmp/metadata.o" "${link[@]}" -o "$tmp/current"
python3 -B Tests/UpstreamSigningCompatibility/profile_fixture_diff.py "$tmp" "$OUT" "$BASE"
