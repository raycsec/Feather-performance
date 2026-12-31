#!/bin/bash
set -euo pipefail
[[ $(uname -s) == Darwin ]] || exit 77
app="$1/Combined.app/Contents"; mkdir -p "$app/MacOS" "$app/Resources" "$1/sample"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.example.feather.storage-preview</string><key>CFBundleExecutable</key><string>Combined</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
models="$app/Resources/Feather.momd"
if [[ $# == 2 ]]; then
    # Make the original product's compiled data available to the same default
    # container initializer the actual App uses. Only our bounded temp data here.
    cp -R "$2" "$models"
    export FEATHER_VERIFY_DEFAULT_COMPILED_MODEL=1
else
    xcrun momc --sdkroot "$(xcrun --sdk macosx --show-sdk-path)" Feather/Backend/Storage/Feather.xcdatamodeld "$app/Resources/Feather.momd"
fi
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx13.0" Feather/Backend/Storage/Startup/{LibraryOpenGate,LibraryStorePresence,SameLibraryStore}.swift Feather/Backend/Storage/CertificateRetirement.swift Tests/PersistencePreview/combined.swift -o "$app/MacOS/Combined"
"$app/MacOS/Combined" "$models" "$1/sample"
