#!/bin/bash
set -euo pipefail
# Same candidate test code/compiler/OS; substitute exactly the inbox implementation.
base=56e9f7d46cf6b4e1c7ee2d9c70c7d80a81d73743
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
src=Feather/Backend/Transfers/DownloadInbox.swift
git show "$base:$src" > "$work/DownloadInbox.swift"
build() {
  swiftc -swift-version 5 -module-cache-path "$work/cache" \
    Feather/Backend/Operations/JobLedger.swift Feather/Backend/Diagnostics/DiagnosticReason.swift SharedProgress/TaskPresentation.swift \
    Feather/Backend/Transfers/DownloadRetry.swift "$1" Feather/Backend/Transfers/InboxProjectionWitness.swift Tests/DownloadInbox/main.swift -o "$2"
}
build "$work/DownloadInbox.swift" "$work/baseline"
rc=0; "$work/baseline" receipt-only-crash >"$work/old.log" 2>&1 || rc=$?
test "$rc" -eq 73
grep -Fq 'assertion: pre-rename receipt-only crash blocked redelivery' "$work/old.log"
echo 'P11 reproduced: actual one-slot inbox blocked by pre-rename receipt-only crash.'
build "$src" "$work/candidate"
"$work/candidate" receipt-only-crash
