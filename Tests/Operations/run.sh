#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
if [ "$(uname -s)" = Darwin ]; then set -- -target "$(uname -m)-apple-macosx13.0"; else set --; fi
"${SWIFTC:-swiftc}" "$@" -module-cache-path "$work/cache" -swift-version 5 Feather/Backend/Operations/JobAdmission.swift Feather/Backend/Operations/JobLedger.swift Feather/Backend/Diagnostics/DiagnosticReason.swift \
  Feather/Backend/Operations/JobWorkspaceCleaner.swift SharedProgress/TaskPresentation.swift Tests/Operations/main.swift -o "$work/job-tests"
"$work/job-tests"
