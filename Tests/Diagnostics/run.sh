#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -parse-as-library -O -module-cache-path "$work/cache" -swift-version 5 \
  SharedProgress/TaskPresentation.swift Feather/Backend/Operations/JobLedger.swift \
  Feather/Backend/Diagnostics/*.swift Tests/Diagnostics/main.swift -o "$work/check"
"$work/check"
