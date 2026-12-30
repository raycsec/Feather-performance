#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
pid=''
cleanup() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT HUP INT TERM
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -module-cache-path "$work/cache" -swift-version 5 \
  Feather/Backend/Operations/JobLedger.swift Feather/Backend/Diagnostics/DiagnosticReason.swift SharedProgress/TaskPresentation.swift \
  Feather/Backend/Transfers/DownloadRetry.swift Feather/Backend/Transfers/DownloadInbox.swift Tests/DownloadInbox/main.swift -o "$work/test-inbox"
python3 -B Tests/DownloadInbox/http-fixture.py "$work" &
pid=$!
n=0
while [ ! -f "$work/port" ] && kill -0 "$pid" 2>/dev/null && [ "$n" -lt 100 ]; do sleep .05; n=$((n+1)); done
test -f "$work/port"
"$work/test-inbox" "$work"
wait "$pid"; pid=''
