#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -module-cache-path "$work/cache" -swift-version 5 \
  Feather/Backend/Operations/JobLedger.swift SharedProgress/TaskPresentation.swift \
  Feather/Backend/Transfers/DownloadInbox.swift Tests/DownloadInbox/main.swift -o "$work/test-inbox"
"$work/test-inbox"
