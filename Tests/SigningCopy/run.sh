#!/bin/sh
set -eu
root="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/feather-signing-copy.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT HUP INT TERM
if [ -z "${MINIZIP_DIR:-}" ]; then
  git clone --quiet --depth=1 --branch 2.1.2 https://github.com/marmelroy/Zip.git "$work/dep"
  test "$(git -C "$work/dep" rev-parse HEAD)" = 67fa55813b9e7b3b9acee9c0ae501def28746d76
  MINIZIP_DIR="$work/dep/Zip/minizip"
fi
python3 - "$root/Tests/ArchiveIO/minizip.sha256" "$MINIZIP_DIR" <<'PY'
import pathlib,hashlib,sys
for row in pathlib.Path(sys.argv[1]).read_text().splitlines():
 d,n=row.split('  ',1);assert hashlib.sha256((pathlib.Path(sys.argv[2])/n).read_bytes()).hexdigest()==d
PY
io="$root/Feather/Utilities/ArchiveIO"; snap="$root/Feather/Backend/Snapshots"; library="$root/Feather/Backend/Library"
for src in "$io/FeatherArchiveIO.c" "$io/Identity/ArchiveIdentityNative.c" "$io/Stream/FARDirectCapture.c" "$snap/FeatherSnapshot.c"; do
 cc -std=gnu11 -Wall -Wextra -Werror -O2 -c "$src" -o "$work/$(basename "$src" .c).o"
done
for unit in ioapi unzip zip; do
 cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$unit.c" -o "$work/$unit.o"
done
crypto=-lcrypto;set --
if [ "$(uname -s)" = Darwin ]; then crypto='';set -- -target "$(uname -m)-apple-macosx13.0";fi
"${SWIFTC:-swiftc}" "$@" -swift-version 5 -parse-as-library -module-cache-path "$work/modules" \
 -import-objc-header "$io/Stream/FARDirectCapture.h" "$io/FeatherArchiveIO.swift" "$io/FeatherMemoryBudget.swift" \
 "$io/Identity/ArchiveImportIndex.swift" "$io/Stream/ArchiveDirectCapture.swift" "$snap/BundleSnapshots.swift" \
 "$library/LegacyLibraryAnchor.swift" "$library/LegacySigningAdmission.swift" "$library/LibraryAppMetadata.swift" \
 "$root/Tests/SigningCopy/Flow.swift" "$work"/*.o -lz $crypto -o "$work/signing-copy"
python3 -B "$root/Tests/SigningCopy/verify.py" "$work/signing-copy" "$work"
