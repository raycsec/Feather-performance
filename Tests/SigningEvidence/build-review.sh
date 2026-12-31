#!/usr/bin/env bash
# Caller owns the private temp output; same production modules as the signing review sheet.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$1
src="$PWD/SigningReviewKit/Sources/PublicSigningMetadata"
mkdir "$tmp/mod"
printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$src" > "$tmp/mod/module.modulemap"
flags=(); link=(-lcrypto)
if [[ -n "${OPENSSL_PREFIX:-}" ]]; then flags+=("-I$OPENSSL_PREFIX/include"); link+=("-L$OPENSSL_PREFIX/lib"); fi
cc -std=gnu11 -Wall -Werror -I"$src/include" "${flags[@]}" -c "$src/metadata.c" -o "$tmp/metadata.o"
swiftc -module-cache-path "$tmp/cache" -I "$tmp/mod" Feather/Backend/Operations/JobAdmission.swift Feather/Backend/SigningReview/*.swift Tests/SigningEvidence/review.swift "$tmp/metadata.o" "${link[@]}" -o "$tmp/review"
