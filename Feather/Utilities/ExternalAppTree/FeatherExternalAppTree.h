#ifndef FEATHER_EXTERNAL_APP_TREE_H
#define FEATHER_EXTERNAL_APP_TREE_H
#include <stdint.h>
// Return errno (0 success). Tree lifetime must be protected by the caller's
// security scope and coordinated read lease. This is a generation identity,
// not a content hash or code signature. Nothing writes the external source.
typedef struct FEAppTree FEAppTree;
typedef int (*fe_app_cancel_cb)(void *);
typedef void (*fe_app_progress_cb)(void *, int64_t, int64_t);
typedef struct {
    uint64_t logical_bytes, clone_bytes, copied_bytes;
    int same_volume;
} FEAppTreeStageStats;
int fe_app_tree_open(const char *, FEAppTree **, fe_app_cancel_cb, void *);
// Open direct .app or exactly one immediate .app child within a chosen folder.
int fe_app_tree_select(const char *, FEAppTree **, fe_app_cancel_cb, void *);
// Reports admitted inventory items at bounded intervals. The total remains
// unknown (-1); this is observation, not a second scan or duration estimate.
int fe_app_tree_select_reporting(const char *, FEAppTree **, fe_app_cancel_cb, fe_app_progress_cb, void *);
const char *fe_app_tree_name(const FEAppTree *);
int fe_app_tree_same(const FEAppTree *, const FEAppTree *);
int fe_app_tree_find(const FEAppTree *, const char *relative, uint64_t *);
typedef struct {
    uint64_t device,inode,size,mode,uid,gid,nlink,mtime_sec,mtime_nsec,ctime_sec,ctime_nsec;
} FEAppTreeIdentity;
int fe_app_tree_identity(const FEAppTree *,uint64_t,FEAppTreeIdentity *);
int fe_app_tree_open_entry(const FEAppTree *,uint64_t,int *);
int fe_app_tree_check_entry(const FEAppTree *,uint64_t,int);
void fe_app_tree_close(FEAppTree *);
uint64_t fe_app_tree_count(const FEAppTree *);
uint64_t fe_app_tree_bytes(const FEAppTree *);
const char *fe_app_tree_path(const FEAppTree *, uint64_t);
uint64_t fe_app_tree_size(const FEAppTree *, uint64_t);
uint32_t fe_app_tree_mode(const FEAppTree *, uint64_t);
// Never export writable-stage scratch permissions for an original bundle member.
uint32_t fe_app_tree_output_mode(const FEAppTree *active, uint64_t index, const FEAppTree *original);
// Caller owns returned file descriptor. Read exactly the reported length,
// check_file before closing, then validate the entire read generation.
int fe_app_tree_open_file(const FEAppTree *, uint64_t, int *);
int fe_app_tree_check_file(const FEAppTree *, uint64_t, int);
int fe_app_tree_check_root(const FEAppTree *);
int fe_app_tree_check_selection(const FEAppTree *); // recheck scoped locator and pinned root identity
int fe_app_tree_validate(const FEAppTree *, fe_app_cancel_cb, void *);
// Strictly reject flags/xattrs/extended ACLs that our direct ZIP or writable
// staging representation cannot guarantee to preserve.
int fe_app_tree_validate_portable_metadata(const FEAppTree *, fe_app_cancel_cb, void *);
// privateEmptyParent must be a caller-owned isolated operation directory.
// Creates appName exclusively; never opens an existing destination for writes.
// Clone bytes count successful COW operations, not physical allocation.
// Copies only within copyBudget; ENOSPC if fallback is not authorized.
int fe_app_tree_stage(const FEAppTree *, const char *privateEmptyParent,
                      const char *appName, uint64_t copyBudget,
                      fe_app_cancel_cb, fe_app_progress_cb, void *, FEAppTreeStageStats *);
// Extended status is specific to the copy preflight, not an inference from
// ENOSPC. COPY_BUDGET means cloning is unavailable and the required copy
// exceeds the caller's budget, after checking actual available space. SPACE
// means a real capacity preflight failed; runtime ENOSPC keeps reason NONE.
// Legacy entry point retains errno semantics and skips this extra distinction.
typedef enum {
    FE_APP_STAGE_NONE = 0,
    FE_APP_STAGE_COPY_BUDGET,
    FE_APP_STAGE_SPACE
} FEAppTreeStageReason;
int fe_app_tree_stage_ex(const FEAppTree *, const char *privateEmptyParent,
                         const char *appName, uint64_t copyBudget,
                         fe_app_cancel_cb, fe_app_progress_cb, void *, FEAppTreeStageStats *,
                         FEAppTreeStageReason *);
#endif
