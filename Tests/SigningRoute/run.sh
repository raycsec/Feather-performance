#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -swift-version 5 -module-cache-path "$work/cache" \
  Feather/Backend/Routes/SigningRoute.swift Tests/SigningRoute/main.swift -o "$work/test"
"$work/test" "$PWD/Tests/SigningRoute/db.py"
