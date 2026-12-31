#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."; w=$(mktemp -d); trap 'rm -rf -- "$w"' EXIT
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0";else set --;fi
swiftc "$@" -swift-version 5 -module-cache-path "$w/cache" -parse-as-library \
 Feather/Backend/Sources/SourceBatch.swift Tests/SourceBatch/main.swift -o "$w/test"
"$w/test"
