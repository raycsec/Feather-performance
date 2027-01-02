#ifndef FEATHER_SNAPSHOT_H
#define FEATHER_SNAPSHOT_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
    uint64_t logical_bytes, new_payload_bytes, entries, manifest_bytes;
    char manifest_sha256[65], app_name[256];
    uint64_t new_stored_bytes; /* actual representation bytes, excluding allocation rounding */
} FSSnapshotStats;
/* Guard foreign-language ABI mirrors before passing a caller-owned output buffer. */
size_t fs_snapshot_stats_size(void);
enum { FS_CAPTURE=1, FS_RESTORE, FS_VALIDATE, FS_DELETE, FS_GC, FS_EXISTS, FS_STREAM };
/* Positive errno on failure. Capture needs a private, quiescent .app.
 * Restore publishes a new .app within an existing private directory. */
int fs_snapshot(int operation,const char *store,const char *uuid,const char *path,
                int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),
                void *context,FSSnapshotStats *stats);
/* Stable, path-free diagnostic codes. Only EBADMSG or a confirmed ESTALE
 * checkpoint difference sets a check. Access and other system I/O failures retain errno. */
enum { FS_CHECK_NONE=0, FS_CHECK_GENERATION=1, FS_CHECK_REFERENCE=2, FS_CHECK_OBJECT=3,
       FS_CHECK_FILE=4, FS_CHECK_MANIFEST=5 };
/* Verify the entire stored tree, then (if nonnull) compare the prior lower-case
 * SHA-256 checkpoint, all under the restore lease and before final publication.
 * A verified different generation sets ESTALE/FS_CHECK_GENERATION. */
int fs_snapshot_restore_checked(const char *store,const char *uuid,const char *path,const char *expected,
                int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *context,
                FSSnapshotStats *stats,int *check);
/* 0=speed/raw, 1=balanced (default), 2=compact. Disable new encoding
 * under thermal/power pressure; existing encodings
 * are always readable. This never rewrites an existing object. */
int fs_snapshot_capture_policy(const char *store,const char *uuid,const char *source,int allow_encoding,
                int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *context,FSSnapshotStats *stats);
/* Synchronous callbacks under a filesystem read lease. Path starts at the
 * .app name, type is 'D', 'L' or 'F'. Links include target and its length.
 * Only regular files receive bytes/end_file (including empty files).
 * Callback buffers live only during the call. Return 0 or positive errno.
 * All sink output remains provisional until fs_snapshot_stream succeeds. */
typedef struct {
    int (*entry)(void *,const char *path,int type,uint32_t mode,int64_t mtime,uint64_t size,const char *target);
    int (*bytes)(void *,const void *,size_t);
    int (*end_file)(void *);
} FSSnapshotSink;
int fs_snapshot_stream(const char *store,const char *uuid,const FSSnapshotSink *sink,
                       int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),
                       void *context,FSSnapshotStats *stats);
/* Checked maintenance only. Preview opens an existing store under a shared
 * lease and never mutates it. Collect repeats preflight under an exclusive
 * lease. Unknown or interrupted transactions require separate recovery.
 * Output is the allocated size of proven orphan INODES at inspection time,
 * not guaranteed free space (e.g. APFS clones). Missing store => zero.
 * No count/bytes on failure. OS failure once unlinking begins can leave a
 * subset of verified orphans already removed; live references are untouched. */
int fs_snapshot_gc_preview(const char *store,int (*cancelled)(void *),void *context,uint64_t *count,uint64_t *allocated);
int fs_snapshot_gc_collect(const char *store,int (*cancelled)(void *),void *context,uint64_t *count,uint64_t *allocated);
/* Explicit checkpoint inspection/cleanup. Never follows a source URL. Busy
 * active work returns EBUSY, replaced token ESTALE. No checkpoint => empty
 * token/zero bytes. pinned_logical is NOT extra or reclaimable allocation. */
int fs_snapshot_checkpoint_info(const char *store,char token[65],uint64_t *pinned_logical);
int fs_snapshot_checkpoint_discard(const char *store,const char *expected_token);
/* Bounded metadata read under one shared lease. No payload scans.
 * added_known=0 for pre-summary format; added is historical insertion,
 * not exclusive or necessarily reclaimable physical storage. */
typedef int (*FSSummaryVisit)(void *,const char *uuid,uint64_t logical,uint64_t added,int added_known,uint64_t stored);
int fs_snapshot_versions(const char *store,FSSummaryVisit visit,int (*cancelled)(void *),void *context);
/* Bounded catalog reads. Paths are relative to .app (root excluded). Resume
 * tokens are a manifest SHA and next ordinal; mismatched generation => ESTALE.
 * Never follow a link or provide partial file data to callers on failure. */
typedef int (*FSPageVisit)(void *,const char *path,int type,uint32_t mode,int64_t mtime,uint64_t size,const char *link);
int fs_snapshot_page(const char *store,const char *uuid,const char *generation,uint64_t ordinal,
                     unsigned limit,FSPageVisit visit,int (*cancelled)(void *),void *context,
                     char generation_out[65],uint64_t *next_ordinal,int *has_more);
int fs_snapshot_read(const char *store,const char *uuid,const char *path,uint64_t max_bytes,
                     int (*bytes)(void *,const void *,size_t),int (*cancelled)(void *),void *context);
/* Generation-scoped projection APIs; direct lookups, never follow links.
 * Small-file callback output is provisional until success. Range (1..65536
 * bytes) copies nothing on failure; verifies the complete sealed recipe and
 * all touched objects, not the bytes of untouched objects. Not a trust API. */
/* Lightweight committed generation identifier for coalescing; not content verification. */
int fs_snapshot_generation(const char *store,const char *uuid,char out[65],int (*cancelled)(void *),void *context);
int fs_snapshot_member_stat(const char *store,const char *uuid,const char *generation,const char *path,
                            int *kind,uint64_t *size,int (*cancelled)(void *),void *context);
int fs_snapshot_read_generation(const char *store,const char *uuid,const char *generation,const char *path,uint64_t max_bytes,
                            int (*bytes)(void *,const void *,size_t),int (*cancelled)(void *),void *context);
int fs_snapshot_read_range(const char *store,const char *uuid,const char *generation,const char *path,
                            uint64_t offset,void *buffer,size_t count,int (*cancelled)(void *),void *context);
#ifdef __cplusplus
}
#endif
#endif
