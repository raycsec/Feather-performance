#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
"${SWIFTC:-swiftc}" -swift-version 5 -module-cache-path "$tmp/modules" Feather/Backend/Library/LibraryWriteMarker.swift Feather/Backend/Library/LibraryAppMetadata.swift Tests/LibraryMarkers/main.swift -o "$tmp/run"
"$tmp/run"
