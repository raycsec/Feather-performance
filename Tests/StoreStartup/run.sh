#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT HUP INT TERM
dir=Feather/Backend/Storage/Startup
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -swift-version 5 -parse-as-library -O -module-cache-path "$d/modules" "$dir/LibraryOpenGate.swift" "$dir/LibraryStorePresence.swift" "$dir/InboxStoreAdmission.swift" Tests/StoreStartup/portable.swift -o "$d/policy"
"$d/policy" "$PWD/Tests/StoreStartup/sqlite-fixture.py"
if [ "$(uname -s)" = Darwin ]; then
	"${SWIFTC:-swiftc}" "$@" -swift-version 5 -parse-as-library -O -module-cache-path "$d/modules" "$dir/LibraryOpenGate.swift" "$dir/LibraryStorePresence.swift" "$dir/SameLibraryStore.swift" Tests/StoreStartup/apple.swift -o "$d/apple"
	"$d/apple"
fi
