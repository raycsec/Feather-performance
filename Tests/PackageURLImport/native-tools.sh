#!/bin/sh
# Build the actual pinned algorithms used by FR.runImport. Requires the already
# resolved local MiniZip sources; this script makes no network requests.
set -eu
cd "$(dirname "$0")/../.."
: "${MINIZIP_DIR:?supply the pinned MiniZip 2.1.2 source checkout}" "${1:?fresh directory}"
out=$1
mkdir "$out"
python3 -B - "$PWD/Tests/ArchiveIO/minizip.sha256" "$MINIZIP_DIR" <<'PY'
import hashlib,sys,pathlib
for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
 h,n=line.split('  ',1);assert hashlib.sha256((pathlib.Path(sys.argv[2])/n).read_bytes()).hexdigest()==h
PY
io="$PWD/Feather/Utilities/ArchiveIO"; snap="$PWD/Feather/Backend/Snapshots"
for f in "$io/FeatherArchiveIO.c" "$io/Identity/ArchiveIdentityNative.c" "$io/Stream/FARDirectCapture.c" "$snap/FeatherSnapshot.c"; do
 cc -std=gnu11 -O2 -c "$f" -o "$out/$(basename "$f" .c).o"
done
for n in ioapi zip unzip; do cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$n.c" -o "$out/$n.o";done
link="-lcrypto";[ "$(uname -s)" != Darwin ] || link=""
cc -std=gnu11 -O2 -I"$io" Tests/ArchiveDirect/native.c "$out"/*.o -pthread -lz $link -o "$out/direct"
cc -std=gnu11 -O2 -I"$io" Tests/ArchiveIO/runner.c "$out"/*.o -pthread -lz $link -o "$out/extract"
cc -std=gnu11 -O2 -I"$snap" Tests/PackageURLImport/cas-stage.c "$out"/*.o -pthread -lz $link -o "$out/stage"
swiftc -swift-version 5 -parse-as-library Feather/Backend/Transfers/PackageDownloadAddress.swift Feather/Backend/Transfers/DownloadInbox.swift Tests/PackageURLImport/PublicTransport.swift -o "$out/transport"
