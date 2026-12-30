#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -parse-as-library -swift-version 5 -module-cache-path "$tmp/cache" \
 Feather/Backend/Operations/JobWorkspaceCleaner.swift Feather/Backend/Storage/SpaceSurvey/*.swift \
 Tests/SpaceSurvey/main.swift -o "$tmp/verify"
"$tmp/verify" "$tmp/fixture"

python3 Tests/SpaceSurvey/test_state_declarations.py
