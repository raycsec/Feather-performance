# Local task diagnostics

Settings → **Task diagnostics** shows the allocated file bytes and the configured
retention ceiling (25,000,000 bytes by default; 1, 5, 10, 25, 50 or 100 MB).
Read pages newest first, filter by the system-generated task UUID and/or errors,
and confirm before clearing matching records or reducing retention. The storage
dashboard uses a read-only summary and does not delete diagnostic records.

Starts, actual phase changes, finite five-second measurement samples, terminal
status and fixed reason, transfer reattachment, interrupted work and workspace
cleanup are associated with their attempt. “Elapsed” is wall time, not CPU time.
A rate is optional, and only a measured same-stage rate is recorded. File names,
input titles, URL paths/queries, credentials, pairing data and error descriptions
are not part of the disk or export format. Older readable task journals are
migrated to ID/enum/counter-only checkpoints; a checkpoint is not a full log.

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
decoded and re-encoded through the typed whitelist. The system share sheet is
only presented after a complete export; dismissing it sends nothing. The
user-selected exported copy remains in that folder and is not part of automatic
retention. A provider/retention conflict fails without publishing a partial
export. Terminating the app mid-export can leave a hidden `.partial` file in
that chosen folder. No provider URL/bookmark is stored after the operation.

Run `bash Tests/Diagnostics/run.sh` with Swift 5.9+ on Ubuntu or macOS; this
exercises the actual production store on synthetic data, not an event-count
estimate. On a device check Files provider access, locking, VoiceOver, selective
deletion, system share cancellation, disk-full behavior and relaunch separately.
