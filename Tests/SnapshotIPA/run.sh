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
for unit in ioapi zip; do
  cc -std=gnu11 -fPIC -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$unit.c" -o "$work/$unit.o"
done
libflag=-shared; crypto=-lcrypto
if [ "$(uname -s)" = Darwin ]; then libflag=-dynamiclib; crypto=; fi
cc -std=gnu11 -fPIC -O2 -Wall -Wextra -Werror -c "$w/FARStreamWriter.c" -o "$work/writer.o"
cc -std=gnu11 -fPIC -O2 -c "$c/FeatherSnapshot.c" -o "$work/store.o"
cc "$libflag" "$work/writer.o" "$work/store.o" "$work/ioapi.o" "$work/zip.o" -lz $crypto -o "$work/exportlib"
python3 -B "$root/Tests/SnapshotIPA/verify.py" "$work/exportlib" "$work"
