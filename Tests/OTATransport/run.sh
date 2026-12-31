#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror Tests/OTATransport/lease_test.c -o "$work/lease"
"$work/lease"
python3 -B Tests/OTATransport/budget_loopback.py
python3 - "$work/synthetic.ipa" <<'PY'
import pathlib, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", compression=zipfile.ZIP_STORED) as ipa:
    ipa.writestr("Payload/Test.app/fixture.bin", bytes(range(256)) * 2600)
# A synthetic Zip64 container with a sparse prefix; no multi-GB data allocation.
with open(pathlib.Path(sys.argv[1]).with_name("large.ipa"), "w+b") as output:
    output.seek(1 << 32)
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_STORED, allowZip64=True) as ipa:
        ipa.writestr("Payload/Test.app/marker", b"AFTER_4GiB")
    output.seek(0)
    with zipfile.ZipFile(output) as ipa:
        assert ipa.read("Payload/Test.app/marker") == b"AFTER_4GiB"
PY
"${SWIFTC:-swiftc}" -module-cache-path "$work/cache" -swift-version 5 -parse-as-library \
  -import-objc-header Feather/Backend/Server/FOTAWriteBudget.h \
  Feather/Backend/Server/OTAPayload.swift Tests/OTATransport/TransportTests.swift -o "$work/check"
"$work/check" "$work/synthetic.ipa"
