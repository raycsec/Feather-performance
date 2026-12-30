#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"; t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
s="$repo/Feather/Backend/Snapshots"; lib="$repo/Feather/Backend/Library"
cc -std=gnu11 -Wall -Wextra -Werror -O2 -c "$s/FeatherSnapshot.c" -o "$t/core.o"
# System Bash 3.2 treats an empty "${array[@]}" as unbound under set -u.
libs=(-lz); if [[ "$(uname)" != Darwin ]]; then libs+=(-lcrypto); fi
swiftc -parse-as-library -swift-version 5 -import-objc-header "$s/FSSnapshotImport.h" \
  "$lib/LegacyLibraryAnchor.swift" "$lib/LegacySnapshotIO.swift" "$lib/LegacySigningAdmission.swift" "$lib/LibraryWriteMarker.swift" "$lib/LegacyAdoption.swift" "$repo/Tests/LegacyMigration/main.swift" \
  "$t/core.o" "${libs[@]}" -o "$t/test"
"$t/test" "$t"
