#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d) || { echo '[inbox] FAIL temp-directory (exit 60)' >&2; exit 60; }
trap 'rm -rf "$work"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
echo '[inbox] phase=compile-native-fixture' >&2
if "${SWIFTC:-swiftc}" "$@" -module-cache-path "$work/cache" -swift-version 5 \
  Feather/Backend/Operations/JobLedger.swift Feather/Backend/Diagnostics/DiagnosticReason.swift SharedProgress/TaskPresentation.swift \
  Feather/Backend/Transfers/DownloadRetry.swift Feather/Backend/Transfers/DownloadInbox.swift Feather/Backend/Transfers/InboxProjectionWitness.swift Tests/DownloadInbox/main.swift -o "$work/test-inbox"
then :
else rc=$?; echo "[inbox] FAIL swift-compile compiler-status=$rc (exit 61)" >&2; exit 61; fi
# One foreground supervisor binds and listens before it launches the executable. No race
# against interpreter cold start, background-shell job status, or a port-file poll.
echo '[inbox] phase=launch-loopback-supervisor' >&2
if python3 -u -B Tests/DownloadInbox/http-fixture.py "$work"; then
  echo '[inbox] PASS supervisor, HTTP sequence, durable delivery and process-recovery suite' >&2
else rc=$?; echo "[inbox] FAIL supervisor status=$rc" >&2; exit "$rc"; fi
# Keep the exact original HTTP retry/receipt trace above; this second, independent
# server exercises only session setup/parallel independent bodies with no retries.
"${SWIFTC:-swiftc}" "$@" -module-cache-path "$work/cache" -swift-version 5 -parse-as-library \
  Feather/Backend/Transfers/DownloadSessionBudget.swift Tests/DownloadInbox/ParallelHTTP/Client.swift -o "$work/parallel-http"
python3 -u -B Tests/DownloadInbox/ParallelHTTP/fixture.py "$work/parallel-http"
