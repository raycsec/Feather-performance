#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
"${SWIFTC:-swiftc}" -module-cache-path "$tmp/modules" Tests/SystemUI/audit.swift -o "$tmp/audit"
"$tmp/audit"
