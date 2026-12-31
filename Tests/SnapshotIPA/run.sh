#!/bin/sh
set -eu
root="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/feather-snapshot-ipa.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT HUP INT TERM
if [ -z "${MINIZIP_DIR:-}" ]; then
  git clone --quiet --depth 1 --branch 2.1.2 https://github.com/marmelroy/Zip.git "$work/dependency"
  test "$(git -C "$work/dependency" rev-parse HEAD)" = 67fa55813b9e7b3b9acee9c0ae501def28746d76
  MINIZIP_DIR="$work/dependency/Zip/minizip"
fi
python3 - "$root/Tests/ArchiveIO/minizip.sha256" "$MINIZIP_DIR" <<'PY'
import hashlib,pathlib,sys
for row in pathlib.Path(sys.argv[1]).read_text().splitlines():
    sha, path = row.split('  ', 1)
    assert sha == hashlib.sha256((pathlib.Path(sys.argv[2])/path).read_bytes()).hexdigest()
PY
c="$root/Feather/Backend/Snapshots"
w="$root/Feather/Utilities/ArchiveIO"
for unit in ioapi zip unzip; do
  cc -std=gnu11 -fPIC -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$unit.c" -o "$work/$unit.o"
done
libflag=-shared; crypto=-lcrypto
if [ "$(uname -s)" = Darwin ]; then libflag=-dynamiclib; crypto=; fi
cc -std=gnu11 -fPIC -O2 -Wall -Wextra -Werror -c "$w/FARStreamWriter.c" -o "$work/writer.o"
cc -std=gnu11 -fPIC -O2 -c "$c/FeatherSnapshot.c" -o "$work/store.o"
cc "$libflag" "$work/writer.o" "$work/store.o" "$work/ioapi.o" "$work/zip.o" -lz $crypto -o "$work/exportlib"
python3 -B "$root/Tests/SnapshotIPA/verify.py" "$work/exportlib" "$work"
cc -std=gnu11 -fPIC -O2 -Wall -Wextra -Werror -c "$w/FeatherArchiveIO.c" -o "$work/archive.o"
cc -std=gnu11 -fPIC -O2 -Wall -Wextra -Werror -c "$root/Tests/SnapshotIPA/observed_writer.c" -o "$work/observed.o"
cc "$libflag" "$work/observed.o" "$work/archive.o" "$work/store.o" "$work/ioapi.o" "$work/zip.o" "$work/unzip.o" -pthread -lz $crypto -o "$work/yieldlib"
python3 -B "$root/Tests/SnapshotIPA/yield.py" "$work/yieldlib" "$work/live-yield"
if command -v "${SWIFTC:-swiftc}" >/dev/null 2>&1; then
  # Import only our small C declarations, exactly as the app does.
  printf '#include "%s"\n#include "%s"\n#include "%s"\n' "$w/FARStreamWriter.h" "$c/FeatherSnapshot.h" "$w/FeatherArchiveIO.h" > "$work/api.h"
  target=""
  if [ "$(uname -s)" = Darwin ]; then target="-target $(uname -m)-apple-macosx13.0"; fi
  "${SWIFTC:-swiftc}" $target -module-cache-path "$work/cache" -swift-version 5 -parse-as-library \
    -import-objc-header "$work/api.h" "$w/FeatherMemoryBudget.swift" "$c/BundleSnapshots.swift" "$w/SnapshotIPA.swift" "$root/Tests/SnapshotIPA/SwiftSmoke.swift" \
    "$work/store.o" "$work/writer.o" "$work/ioapi.o" "$work/zip.o" "$work/unzip.o" "$work/archive.o" -lz $crypto -o "$work/swift-smoke"
  "$work/swift-smoke" "$work/swift-fixture"
  cc -std=gnu11 -O2 -Wall -Wextra -Werror -c "$w/FARPrivateExport.c" -o "$work/export.o"
  "${SWIFTC:-swiftc}" $target -module-cache-path "$work/cache" -swift-version 5 -parse-as-library \
    -import-objc-header "$work/api.h" "$w/FeatherMemoryBudget.swift" "$c/BundleSnapshots.swift" "$w/SnapshotIPA.swift" "$w/SharedSnapshotIPA.swift" \
    "$root/Feather/Backend/Storage/SpaceSurvey/WorkspaceUseLease.swift" "$root/Feather/Backend/Operations/JobWorkspaceCleaner.swift" \
    "$root/Tests/SnapshotIPA/SharedSmoke.swift" "$work/store.o" "$work/writer.o" "$work/export.o" \
    "$work/ioapi.o" "$work/zip.o" "$work/unzip.o" "$work/archive.o" -lz $crypto -o "$work/shared-smoke"
  "$work/shared-smoke" "$work/shared-fixture"
  python3 -B - "$work/shared-fixture/Documents/Archives/sole.ipa" <<'PYTHON'
import sys,zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    assert z.testzip() is None
    assert z.getinfo('Payload/Authorized.app/resource').file_size == 16 * 1024 * 1024
PYTHON
fi
