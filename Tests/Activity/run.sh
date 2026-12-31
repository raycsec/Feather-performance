#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
if [ "$(uname -s)" = Darwin ]; then
	set -- -target "$(uname -m)-apple-macosx13.0"
else
	set --
fi
swiftc "$@" -module-cache-path "$tmp/module-cache" Feather/Backend/Operations/JobLedger.swift Feather/Backend/Diagnostics/DiagnosticReason.swift SharedProgress/TaskPresentation.swift \
	Feather/Backend/Operations/JobExecutionMode.swift Feather/Views/Jobs/JobActivitySelection.swift Feather/Views/Jobs/JobActivityBinding.swift Feather/Views/Jobs/JobPresentation.swift Feather/Views/Jobs/JobPace.swift Tests/Activity/main.swift -o "$tmp/test"
"$tmp/test"
