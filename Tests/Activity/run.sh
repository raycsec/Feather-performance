#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
if [ "$(uname -s)" = Darwin ]; then
	# The native host suite alone excludes iOS-only ActivityKit declarations.
	# Use the real iPhoneOS SDK at both sides of the 16.2 availability boundary.
	sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
	for version in 16.1 16.2; do
		xcrun --sdk iphoneos swiftc -typecheck -sdk "$sdk" -target "arm64-apple-ios$version" \
			-module-cache-path "$tmp/iphoneos-module-cache" Feather/Views/Jobs/JobActivityLiveness.swift
	done
	set -- -target "$(uname -m)-apple-macosx13.0"
else
	set --
fi
swiftc "$@" -module-cache-path "$tmp/module-cache" Feather/Backend/Operations/JobLedger.swift Feather/Backend/Diagnostics/DiagnosticReason.swift SharedProgress/TaskPresentation.swift \
	Feather/Backend/Operations/JobExecutionMode.swift Feather/Views/Jobs/JobActivitySelection.swift Feather/Views/Jobs/JobActivityBinding.swift Feather/Views/Jobs/JobPresentation.swift Feather/Views/Jobs/JobPace.swift Tests/Activity/main.swift -o "$tmp/test"
"$tmp/test"
