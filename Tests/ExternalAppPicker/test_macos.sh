#!/bin/sh
# Native Swift metadata acceptance; separate from Files/iPhone or installation.
set -eu
cd "$(dirname "$0")/../.."
test "$(uname)" = Darwin || { echo "Requires macOS + Xcode"; exit 77; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
util=Feather/Utilities
cat > "$w/bridge.h" <<HDR
#include "$PWD/$util/ExternalAppTree/FeatherExternalAppTree.h"
#include "$PWD/$util/ExternalApp/ExternalAppProgram.h"
HDR
for c in "$util/ExternalAppTree/FeatherExternalAppTree.c" "$util/ExternalApp/ExternalAppProgram.c" "$util/SignaturePresence/FPSignaturePresence.c"; do
   xcrun clang -Wall -Wextra -Werror -O2 -c "$c" -o "$w/$(basename "$c").o"
done
xcrun swiftc -import-objc-header "$w/bridge.h" "$util/ExternalApp/ExternalAppInspection.swift" \
    Tests/ExternalAppPicker/main.swift "$w"/*.o -o "$w/check"
"$w/check" "$w"
