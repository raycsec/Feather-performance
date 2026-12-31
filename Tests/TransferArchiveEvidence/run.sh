#!/usr/bin/env bash
# Build the production native/inbox readers; exercise synthetic HTTP without touching user data.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
case ${1:-} in '') echo "usage: $0 /fresh/out.json [--allow-observed-source-failure] [fixture.ipa ...]" >&2; exit 2;; esac
report="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; shift
opt=()
if [[ ${1:-} == --allow-observed-source-failure ]];then opt=("$1");shift;fi
if [[ -z ${MINIZIP_DIR:-} ]];then echo 'Set MINIZIP_DIR to the pinned Zip 2.1.2 minizip directory.' >&2; exit 2;fi
w="$(mktemp -d)"; trap 'rm -rf -- "$w"' EXIT
src="${ARCHIVE_SOURCE_ROOT:-$root}"
transfer="${TRANSFER_SOURCE_ROOT:-$root}"
legacy=()
if ! grep -q 'case invalid.*webPageResponse' "$transfer/Feather/Backend/Transfers/DownloadInbox.swift";then
    legacy=(-D LEGACY_INBOX_WITNESS);opt+=(--legacy-html-diagnostic)
fi
python3 -B - "$src/Tests/ArchiveIO/minizip.sha256" "$MINIZIP_DIR" <<'PY'
import hashlib,pathlib,sys
for row in pathlib.Path(sys.argv[1]).read_text().splitlines():
    h,n=row.split('  ',1);assert hashlib.sha256((pathlib.Path(sys.argv[2])/n).read_bytes()).hexdigest()==h
PY
io="$src/Feather/Utilities/ArchiveIO";snap="$src/Feather/Backend/Snapshots"
for source in "$io/FeatherArchiveIO.c" "$io/Identity/ArchiveIdentityNative.c" "$io/Stream/FARDirectCapture.c" "$snap/FeatherSnapshot.c";do
  cc -std=gnu11 -O2 -c "$source" -o "$w/$(basename "$source" .c).o"
done
for unit in ioapi unzip zip;do cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$unit.c" -o "$w/$unit.o";done
crypto=();target=();if [[ $(uname -s) == Darwin ]];then target=(-target "$(uname -m)-apple-macosx13.0");else crypto=(-lcrypto);fi
cc -std=gnu11 -O2 -I"$io" "$src/Tests/ArchiveDirect/native.c" "$w"/*.o -pthread -lz ${crypto[@]+"${crypto[@]}"} -o "$w/native"
cc -std=gnu11 -O2 -I"$io" "$src/Tests/ArchiveIO/runner.c" "$w"/*.o -pthread -lz ${crypto[@]+"${crypto[@]}"} -o "$w/stager"
swiftc ${legacy[@]+"${legacy[@]}"} ${target[@]+"${target[@]}"} -swift-version 5 -module-cache-path "$w/cache" "$transfer/Feather/Backend/Operations/JobLedger.swift" \
  "$transfer/Feather/Backend/Diagnostics/DiagnosticReason.swift" "$transfer/SharedProgress/TaskPresentation.swift" \
  "$transfer/Feather/Backend/Transfers/DownloadRetry.swift" "$transfer/Feather/Backend/Transfers/DownloadInbox.swift" \
  "$root/Tests/TransferArchiveEvidence/main.swift" -o "$w/collector"
if [[ $# == 0 ]];then
   python3 -B - "$w/own.ipa" <<'PY'
import zipfile,plistlib,sys
with zipfile.ZipFile(sys.argv[1],'w',compression=zipfile.ZIP_STORED) as z:
    z.writestr('Payload/Own.app/Info.plist',plistlib.dumps({'CFBundleIdentifier':'org.example.fixture','CFBundleExecutable':'Own','CFBundleVersion':'1'}))
    z.writestr('Payload/Own.app/Own',b'original test bytes only')
PY
   set -- "$w/own.ipa"
fi
python3 -B "$root/Tests/TransferArchiveEvidence/run_probe.py" --collector "$w/collector" --native "$w/native" --stager "$w/stager" \
    --result "$report" ${opt[@]+"${opt[@]}"} "$@"
