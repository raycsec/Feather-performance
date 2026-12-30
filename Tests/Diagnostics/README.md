# Local task diagnostics

Settings → **Task diagnostics** shows the allocated file bytes and the configured
retention ceiling (25,000,000 bytes by default; 1, 5, 10, 25, 50 or 100 MB).
Read pages newest first, filter by the system-generated task UUID and/or errors,
and confirm before clearing matching records or reducing retention. The storage
dashboard uses a read-only summary and does not delete diagnostic records.

Starts, actual phase changes, finite five-second measurement samples, terminal
status and fixed reason, transfer reattachment, interrupted work and workspace
cleanup are associated with their attempt. “Elapsed” is wall time, not CPU time.
A rate is optional, and only a measured same-stage rate is recorded. The default
error summary and next step are localized (English source/Simplified Chinese;
existing translations elsewhere are unchanged). Expand Details for the stage,
stable reason and task UUID. Device-only context can include a selected IPA
filename with its parent directory (not a full provider URL), the bundle ID
and a known NSError domain plus numeric code. Metadata is bounded, validated and
revalidated when reading: no raw NSError/userInfo, content, source URLs, headers,
query strings, cookies, pairing/key material or arbitrary log message API. The
original selected file is never modified. The separate operation journal stores
the stable reason, not the technical context or free-form title/detail.

The store holds complete UTF-8 JSON lines in 64 KiB segments under private
Application Support. Writes serialize off the main thread. Atomic same-directory
replacement leaves either the prior complete segment or the new one; an
unfinished `.pending` file is discarded on reopen. The segment budget reserves
two segments for replacement/metadata; unlike a maximum-row count, the bound
does not grow with task count. The first opportunity to log reclaims obsolete
segments. Progress is deliberately sampled and coalesced; an abrupt process
termination can lose not-yet-committed samples. An inaccessible/full volume is
reported rather than blocking signing or collecting unbounded events in RAM.

Export is strictly opt-in: select a destination folder in Files. Each segment is
decoded and re-encoded through the typed whitelist. The “Include local details
in export” switch starts OFF; unless explicitly enabled, filename, relative
path, bundle ID and system codes are removed before sharing. The system share sheet is
only presented after a complete export; dismissing it sends nothing. The
user-selected exported copy remains in that folder and is not part of automatic
retention. A provider/retention conflict fails without publishing a partial
export. Terminating the app mid-export can leave a hidden `.partial` file in
that chosen folder. No provider URL/bookmark is stored after the operation.

Run `bash Tests/Diagnostics/run.sh` with Swift 5.9+ on Ubuntu or macOS; this
exercises the actual production store on synthetic data, not an event-count
estimate. On a device check Files provider access, locking, VoiceOver, selective
deletion, system share cancellation, disk-full behavior and relaunch separately.

`Tests/ArchiveIO/run.sh` additionally feeds 7 synthetic ZIP64 inputs through
the production C/Swift reader: missing/multiple main app, unexpected wrapper,
missing/empty Info.plist, failed CRC, and a real destination-capacity preflight
forced by a reserve larger than the volume. It checks the result after journal
reload, the selected task's private event, its privacy-filtered export and that
source bytes remain unchanged. This fixture tests real ZIP64 records on small
packages, not throughput. It does not test Apple trust decisions, removable
volumes, denied Files grants, or system confirmation UI on a device.
