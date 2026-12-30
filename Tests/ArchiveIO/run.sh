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
cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -I"$root/Feather/Utilities/ArchiveIO" \
  "$root/Tests/ArchiveIO/runner.c" "$work/feather.o" \
  "$MINIZIP_DIR/ioapi.c" "$MINIZIP_DIR/unzip.c" "$MINIZIP_DIR/zip.c" -lz -o "$work/runner"
python3 "$root/Tests/ArchiveIO/fixtures.py" "$work/runner" "$work"
if [ -n "${FEATHER_EXTRACTOR_OUT:-}" ]; then cp "$work/runner" "$FEATHER_EXTRACTOR_OUT"; fi
