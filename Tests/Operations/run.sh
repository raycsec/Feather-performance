#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
"${SWIFTC:-swiftc}" -module-cache-path "$work/cache" -swift-version 5 Feather/Backend/Operations/JobAdmission.swift Feather/Backend/Operations/JobLedger.swift \
  Feather/Backend/Operations/JobWorkspaceCleaner.swift Tests/Operations/main.swift -o "$work/job-tests"
"$work/job-tests"
