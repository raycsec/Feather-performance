#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
"${SWIFTC:-swiftc}" -module-cache-path "$work/cache" -swift-version 5 Feather/Backend/Security/PrivateMaterialStore.swift Feather/Backend/Security/CertificateSecret.swift Tests/PrivateMaterials/main.swift -o "$work/test"
"$work/test"
