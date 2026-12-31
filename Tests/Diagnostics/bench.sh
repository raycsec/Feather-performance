#!/bin/sh
# Pass the path to a second checkout to use the same fixture with another revision.
set -eu
testdir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source_root=${1:-"$testdir/../.."}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -swift-version 5 -O -parse-as-library -module-cache-path "$out/cache" \
 "$source_root"/SharedProgress/TaskPresentation.swift "$source_root"/Feather/Backend/Operations/JobLedger.swift \
 "$source_root"/Feather/Backend/Diagnostics/*.swift "$testdir"/search-benchmark.swift -o "$out/bench"
"$out/bench"
