#ifndef FEATHER_DIRECT_CAPTURE_H
#define FEATHER_DIRECT_CAPTURE_H
#include "FARStreamPlan.h"
#include "../../../Backend/Snapshots/FSSnapshotImport.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
    FSSnapshotStats snapshot;
    uint64_t index_bytes;
    FARReplayStats replay; /* actual work on this attempt, not a speed estimate */
    int32_t sink_errno, abort_errno, commit_attempted;
} FARDirectCaptureResult;
/* Success: exactly one new immutable version was committed. FALLBACK is
   returned only before starting any transaction. Never deletes an existing
   version. On a commit/fsync error reconcile the caller's pending marker. */
FARResult FARCaptureOriginal(FAIFile *pin,const char *store,const char *uuid,int policy,
                             uint64_t indexBudget,unsigned chunkBytes,uint64_t reserveBytes,
                             FARProgress progress,void *context,FARDirectCaptureResult *out);
FARResult FARCaptureOriginalDetailed(FAIFile *pin,const char *store,const char *uuid,int policy,
                             uint64_t indexBudget,unsigned chunkBytes,uint64_t reserveBytes,
                             FARProgress progress,void *context,FARDirectCaptureResult *out,FARPlanIssue *issue);
#ifdef __cplusplus
}
#endif
#endif
