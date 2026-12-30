#!/bin/bash
# Independent Mac host checks. Report every failing suite, then fail the job;
# never let a later pass hide an earlier failure. No device identities required.
set -u
cd "$(dirname "$0")/.." || exit 1
failures=0
check() {
    local title="$1" rc=0
    shift
    echo "::group::$title"
    "$@" || rc=$?
    echo "::endgroup::"
    if [[ "$rc" -ne 0 ]]; then
        echo "::error title=$title::Native check exited with status $rc"
        failures=$((failures+1))
    fi
}
for name in Operations ByteReporting LibraryMarkers SigningRoute LegacyMigration SystemUI DownloadInbox SnapshotCodec Activity OTATransport PreviewCache SpaceSurvey Diagnostics PrivateMaterials; do
    check "$name" bash "Tests/$name/run.sh"
done
check Snapshots python3 -B Tests/Snapshots/test_snapshots.py
check Streamed-import-sink python3 -B Tests/Snapshots/test_import_sink.py
check Signature-presence python3 -B Tests/SignaturePresence/test_presence.py
check Snapshotted-projection python3 -B Tests/SnapshotProjection/test_projection.py
check Extent-storage python3 -B Tests/Storage/test_extent_store.py
check Local-packaging python3 -B Tests/Distribution/test_packaging.py
if [[ "$failures" != 0 ]]; then echo "$failures independent macOS suites failed"; exit 1; fi
