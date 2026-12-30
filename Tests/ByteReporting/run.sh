#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT HUP INT TERM
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -O -swift-version 6 -module-cache-path "$out/modules" Feather/Backend/Operations/ByteSampleGate.swift Tests/ByteReporting/Run.swift -o "$out/samples"
"$out/samples"
