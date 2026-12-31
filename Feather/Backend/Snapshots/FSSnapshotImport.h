#ifndef FEATHER_SNAPSHOT_IMPORT_H
#define FEATHER_SNAPSHOT_IMPORT_H
#include "FeatherSnapshot.h"
#ifdef __cplusplus
extern "C" {
#endif
/* Capture the real immediate child of a caller-pinned, private directory.
 * Never resolves parent_fd through a pathname. Caller retains fd ownership. */
int fs_snapshot_capture_at(const char *store,const char *uuid,int parent_fd,const char *app_name,int policy,
                           int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),
                           void *context,FSSnapshotStats *stats);
typedef struct FSSnapshotImport FSSnapshotImport;
/* Trusted pinned-archive producer: plan ALL members before begin. Submit its
 * directory/file entries in component-wise Unicode canonical-caseless sibling order (ASCII order unchanged), DFS.
 * Root is the actual .app; include every implicit parent directory explicitly.
 * entry_count includes root/D; logical_bytes counts F only. No link/special
 * nodes, traversal, case aliases, extra security metadata or lossy conversion.
 * Mode contains permissions only; mtime is normalized POSIX seconds.
 * Single thread owns tx; callbacks must not reenter the store. Hold tx only
 * during actual consumption. Call abort on ALL reader/checksum/source errors.
 */
int fs_snapshot_import_begin(const char *store,const char *uuid,uint64_t logical_bytes,
                             uint64_t entry_count,int encoding_policy,int (*cancelled)(void *),
                             void (*progress)(void *,int64_t,int64_t),void *context,FSSnapshotImport **out);
/* sink callbacks accept the FSSnapshotImport* as their opaque context.
 * Each end_file MUST follow a successful source CRC + declared length check.
 * Errors stick; once an event is rejected the transaction can never publish. */
const FSSnapshotSink *fs_snapshot_import_sink(void);
/* Native directory producer: an already verified, pinned regular file or
 * directory descriptor. Preserve exact representable metadata; reject
 * native metadata that cannot be restored by this snapshot format. The
 * producer checks the fd after consumption and the full generation before
 * commit. Descriptor stays caller-owned. */
int fs_snapshot_import_native_entry(FSSnapshotImport *tx,const char *path,int fd);
/* Optional single complete-member restart. Bind only a complete SHA-256 of
 * the SAME unchanged pinned original. For schema=1 call resume_member AFTER
 * each F entry (including small/empty ones), before reading its payload.
 * ordinal is the 1-based normalized DFS entry count INCLUDING all directories.
 * The producer must verify current central entry metadata/source identity.
 * restored=1: this exact member was already verified through end_file by CAS;
 * do not inflate or end it again. 0: ordinary full inflate/CRC/end_file.
 * Only the first economical, simple-recipe member can occupy the global slot. */
int fs_snapshot_import_checkpoint_enable(FSSnapshotImport *tx,const uint8_t source_sha256[32],uint64_t original_size,uint32_t plan_schema);
int fs_snapshot_import_resume_member(FSSnapshotImport *tx,uint64_t ordinal,uint32_t crc,int *restored);
/* Only commit after the producer's ENTIRE plan, member CRCs and pinned input
 * identity were verified. Commit/abort both consume *tx and set it to NULL.
 * A final sync failure has uncertain publication outcome: reconcile the private
 * pending marker and retain original input. Never publish a row on an error. */
int fs_snapshot_import_commit(FSSnapshotImport **tx,FSSnapshotStats *result);
int fs_snapshot_import_abort(FSSnapshotImport **tx);
#ifdef __cplusplus
}
#endif
#endif
