#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
src=Feather/Backend/Storage/PreviewCache
cc -O2 -Wall -Wextra -Werror -c "$src/FeatherPreviewFiles.c" -o "$tmp/preview.o"
python3 -B Tests/PreviewCache/test_public_files.py
extra=(); apple=()
if [[ "$(uname -s)" == Linux ]]; then extra+=(-lcrypto); else apple+=(-target "$(uname -m)-apple-macosx13.0" "$src/PreviewArtworkPixels.swift"); fi
swiftc -swift-version 5 -parse-as-library -module-cache-path "$tmp/ModuleCache" \
  -import-objc-header "$src/FeatherPreviewFiles.h" "$src/PublicPreviewCache.swift" "$src/PublicSourceArtwork.swift" \
  ${apple[@]+"${apple[@]}"} \
  Tests/PreviewCache/main.swift "$tmp/preview.o" ${extra[@]+"${extra[@]}"} -o "$tmp/test"
"$tmp/test" "$tmp/fixture"
