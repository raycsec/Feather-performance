#!/bin/sh
set -eu
root="$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/feather-zip-direct.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT HUP INT TERM
if [ -z "${MINIZIP_DIR:-}" ]; then
  git clone --quiet --depth=1 --branch 2.1.2 https://github.com/marmelroy/Zip.git "$work/dep"
  test "$(git -C "$work/dep" rev-parse HEAD)" = 67fa55813b9e7b3b9acee9c0ae501def28746d76
  MINIZIP_DIR="$work/dep/Zip/minizip"
fi
python3 - "$root/Tests/ArchiveIO/minizip.sha256" "$MINIZIP_DIR" <<'PY'
import pathlib,hashlib,sys
for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
 d,n=line.split('  ',1);assert hashlib.sha256((pathlib.Path(sys.argv[2])/n).read_bytes()).hexdigest()==d
PY
io="$root/Feather/Utilities/ArchiveIO"; snap="$root/Feather/Backend/Snapshots"
for source in "$io/FeatherArchiveIO.c" "$io/Identity/ArchiveIdentityNative.c" "$io/Stream/FARDirectCapture.c" "$snap/FeatherSnapshot.c"; do
 cc -std=gnu11 -Wall -Wextra -Werror -O2 -c "$source" -o "$work/$(basename "$source" .c).o"
done
for unit in ioapi unzip zip; do
 cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$unit.c" -o "$work/$unit.o"
done
crypto="-lcrypto";target=""
if [ "$(uname -s)" = Darwin ]; then crypto="";target="-target $(uname -m)-apple-macosx13.0"; fi
cc -std=gnu11 -O2 -I"$io" "$root/Tests/ArchiveDirect/native.c" "$work"/*.o -pthread -lz $crypto -o "$work/native"
cc -std=gnu11 -O2 -Wall -Wextra -Werror -I"$io" "$root/Tests/ArchiveDirect/time_extra_route.c" "$work"/*.o -pthread -lz $crypto -o "$work/time_extra_route"
python3 -B "$root/Tests/ArchiveDirect/time_extra.py" "$work/time_extra_route" --swift-control "$work/conflicting-time.ipa"
if [ -n "${FEATHER_IMU424_REPORT:-}" ]; then
  python3 -B "$root/Tests/ArchiveDirect/pinned_imu_witness.py" "$work/time_extra_route" "$FEATHER_IMU424_REPORT"
fi
python3 -B "$root/Tests/ArchiveDirect/fixtures.py" "$work/native" "$work"
python3 -B "$root/Tests/ArchiveDirect/checkpoint.py" "$work/native" "$work"
if command -v swiftc >/dev/null 2>&1; then
 swiftc $target -swift-version 5 -O -parse-as-library -module-cache-path "$work/modules" \
  -import-objc-header "$io/Stream/FARDirectCapture.h" "$io/FeatherArchiveIO.swift" "$io/FeatherMemoryBudget.swift" \
  "$io/Identity/ArchiveImportIndex.swift" "$io/Stream/ArchiveDirectCapture.swift" "$root/Tests/ArchiveDirect/Flow.swift" \
  "$work"/*.o -lz $crypto -o "$work/swift-flow"
 "$work/swift-flow" "$work"
fi
if [ "${FEATHER_TRY_PIPELINE:-0}" = 1 ]; then
 cc -std=gnu11 -O2 -Wall -Wextra -Werror -I"$io" "$root/Tests/ArchiveDirect/pipeline_probe.c" "$work"/*.o -pthread -lz $crypto -o "$work/pipeline-probe"
 python3 -B "$root/Tests/ArchiveDirect/pipeline_bench.py" "$work/pipeline-probe" "$work"
fi
