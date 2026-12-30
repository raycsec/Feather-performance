#!/bin/sh
set -eu
root="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/feather-identity.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT HUP INT TERM
if [ -z "${MINIZIP_DIR:-}" ]; then
  git clone --quiet --depth=1 --branch 2.1.2 https://github.com/marmelroy/Zip.git "$work/dep"
  test "$(git -C "$work/dep" rev-parse HEAD)" = 67fa55813b9e7b3b9acee9c0ae501def28746d76
  MINIZIP_DIR="$work/dep/Zip/minizip"
fi
python3 - "$root/Tests/ArchiveIO/minizip.sha256" "$MINIZIP_DIR" <<'PY'
import sys, pathlib, hashlib
for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
    digest,name=line.split('  ',1)
    assert hashlib.sha256((pathlib.Path(sys.argv[2])/name).read_bytes()).hexdigest()==digest
PY
io="$root/Feather/Utilities/ArchiveIO"
cc -std=gnu11 -O2 -Wall -Wextra -Werror -c "$io/FeatherArchiveIO.c" -o "$work/io.o"
cc -std=gnu11 -O2 -Wall -Wextra -Werror -c "$io/Identity/ArchiveIdentityNative.c" -o "$work/id.o"
cc -std=gnu11 -O2 -Wall -Wextra -Werror -c "$root/Feather/Backend/Snapshots/FeatherSnapshot.c" -o "$work/snap.o"
printf '#include "%s"\n#include "%s"\n' "$io/FeatherArchiveIO.h" "$root/Feather/Backend/Snapshots/FeatherSnapshot.h" > "$work/testbridge.h"
for unit in ioapi unzip zip; do
  cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$unit.c" -o "$work/$unit.o"
done
system_crypto="-lcrypto";target=""
if [ "$(uname -s)" = Darwin ]; then system_crypto="";target="-target $(uname -m)-apple-macosx13.0"; fi
cc -std=gnu11 -O2 -Wall -Wextra -Werror -I"$io" "$root/Tests/ArchiveIdentity/native.c" "$work"/*.o -lz -pthread $system_crypto -o "$work/native"
python3 -B "$root/Tests/ArchiveIdentity/make_fixtures.py" "$work"
mkdir "$work/native-out"
"$work/native" "$work/original.ipa" "$work/native-out" "$(cat "$work/expected.sha")" "$work/lock"
if [ "${FEATHER_ID_LARGE:-0}" = 1 ]; then
  mkdir "$work/large-out"
  "$work/native" "$work/large-original.ipa" "$work/large-out" "$(cat "$work/expected-large.sha")" "$work/large-lock"
fi
if [ "${FEATHER_NATIVE_ONLY:-0}" = 1 ]; then exit 0; fi
swiftc $target -swift-version 5 -O -parse-as-library -module-cache-path "$work/modules" -import-objc-header "$work/testbridge.h" \
 "$io/FeatherArchiveIO.swift" "$io/FeatherMemoryBudget.swift" "$io/Identity/ArchiveImportIndex.swift" "$root/Tests/ArchiveIdentity/Flow.swift" \
 "$work"/*.o -lz $system_crypto -o "$work/swift-flow"
"$work/swift-flow" "$work"
