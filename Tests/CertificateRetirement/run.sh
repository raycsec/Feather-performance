#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
[ "$(uname -s)" = Darwin ] || { echo 'SKIP Apple Core Data / momc unavailable'; exit 77; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="$work/RetirementTests.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
cat > "$app/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.example.feather.retirement-tests</string><key>CFBundleExecutable</key><string>RetirementTests</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
EOF
xcrun momc --sdkroot "$(xcrun --sdk macosx --show-sdk-path)" Feather/Backend/Storage/Feather.xcdatamodeld "$app/Resources/Feather.momd"
xcrun --sdk macosx swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" Feather/Backend/Storage/CertificateRetirement.swift Tests/CertificateRetirement/main.swift -o "$app/MacOS/RetirementTests"
"$app/MacOS/RetirementTests" "$app/Resources/Feather.momd" "$work"
