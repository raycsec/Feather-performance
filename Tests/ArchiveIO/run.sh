#!/bin/sh
set -eu
root="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/feather-archiveio.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT HUP INT TERM
if [ -z "${MINIZIP_DIR:-}" ]; then
  git clone --quiet --depth=1 --branch 2.1.2 https://github.com/marmelroy/Zip.git "$work/dependency"
  test "$(git -C "$work/dependency" rev-parse HEAD)" = 67fa55813b9e7b3b9acee9c0ae501def28746d76
  MINIZIP_DIR="$work/dependency/Zip/minizip"
fi
python3 - "$root" "$MINIZIP_DIR" <<'PY'
import hashlib, pathlib, sys
root,dep=map(pathlib.Path,sys.argv[1:])
for row in (root/'Tests/ArchiveIO/minizip.sha256').read_text().splitlines():
    expected,name = row.split('  ',1)
    if hashlib.sha256((dep/name).read_bytes()).hexdigest()!=expected: raise SystemExit('Unexpected pinned dependency content: '+name)
for name in ['unzip.h','ioapi.h','zip.h']:
    if (dep/'include'/name).read_bytes()!=(root/'ThirdPartyNotices/ArchiveIOMiniZip'/name).read_bytes(): raise SystemExit('Mismatched declarations: '+name)
PY
cc -std=gnu11 -Wall -Wextra -Werror -O2 -c "$root/Feather/Utilities/ArchiveIO/FeatherArchiveIO.c" -o "$work/feather.o"
for unit in ioapi unzip zip; do
  cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$unit.c" -o "$work/$unit.o"
done
cc -std=gnu11 -O2 -I"$root/Feather/Utilities/ArchiveIO" \
  "$root/Tests/ArchiveIO/runner.c" "$work/feather.o" "$work/ioapi.o" "$work/unzip.o" "$work/zip.o" -pthread -lz -o "$work/runner"
cc -std=gnu11 -Wall -Wextra -Werror -O2 -I"$root/Feather/Utilities/ArchiveIO" \
  "$root/Tests/ArchiveIO/gate.c" "$work/feather.o" "$work/ioapi.o" "$work/unzip.o" "$work/zip.o" -pthread -lz -o "$work/gate"
"$work/gate"
cc -std=gnu11 -Wall -Wextra -Werror -O2 -I"$root/Feather/Utilities/ArchiveIO" \
  "$root/Tests/ArchiveIO/runner.c" "$root/Tests/ArchiveIO/partial_launch.c" \
  "$work/ioapi.o" "$work/unzip.o" "$work/zip.o" -pthread -lz -o "$work/limited-runner"
cc -std=gnu11 -Wall -Wextra -Werror -O2 -I"$root/Feather/Utilities/ArchiveIO" \
  "$root/Tests/Memory/roundtrip.c" "$work/feather.o" "$work/ioapi.o" "$work/unzip.o" "$work/zip.o" -pthread -lz -o "$work/roundtrip"
mkdir "$work/roundtrip-files"
"$work/roundtrip" "$work/roundtrip-files"
if command -v swiftc >/dev/null 2>&1; then
  swift_target=""
  if [ "$(uname -s)" = Darwin ]; then swift_target="-target $(uname -m)-apple-macosx13.0"; fi
  python3 -B "$root/Tests/Diagnostics/zip64-fixtures.py" "$work/issues"
  swiftc $swift_target -module-cache-path "$work/module-cache" -swift-version 5 -parse-as-library -O -import-objc-header "$root/Feather/Utilities/ArchiveIO/FeatherArchiveIO.h" \
    "$root/Feather/Utilities/ArchiveIO/FeatherArchiveIO.swift" "$root/Feather/Utilities/ArchiveIO/FeatherMemoryBudget.swift" "$root/Tests/ArchiveIO/SwiftSmoke.swift" \
    "$root/Tests/Diagnostics/ArchiveFailureFlow.swift" "$root/SharedProgress/TaskPresentation.swift" "$root/Feather/Backend/Operations/JobLedger.swift" "$root"/Feather/Backend/Diagnostics/*.swift \
    "$work/feather.o" "$work/ioapi.o" "$work/unzip.o" "$work/zip.o" -lz -o "$work/swift-smoke"
  "$work/swift-smoke" "$work/swift-fixture" "$work/issues"
fi
python3 -B "$root/Tests/ArchiveIO/fixtures.py" "$work/runner" "$work"
if [ -n "${FEATHER_EXTRACTOR_OUT:-}" ]; then cp "$work/runner" "$FEATHER_EXTRACTOR_OUT"; fi
