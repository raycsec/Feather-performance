#ifndef FEATHER_ARCHIVE_STREAM_PLAN_H
#define FEATHER_ARCHIVE_STREAM_PLAN_H
#include "../FeatherArchiveIO.h"
#include "../../../Backend/Snapshots/FeatherSnapshot.h"
#ifdef __cplusplus
extern "C" {
#endif
typedef struct FARStreamPlan FARStreamPlan;
typedef struct {
    uint64_t regular_bytes, entry_count, index_bytes;
    char app_name[256];
} FARStreamPlanInfo;
/* Entire plan+layout validation BEFORE opening a CAS transaction.
   All sources must be pinned open for the plan lifetime. FALLBACK means
   valid-but-unsupported representation or metadata budget, not corruption. */
FARResult FARPrepareStream(int fd,uint64_t metadataBudget,FARProgress cb,void *user,
                           FARStreamPlan **out,FARStreamPlanInfo *info);
void FARFreeStream(FARStreamPlan *plan);
/* Synchronous single-owner replay; consumer errno is returned separately
   from producer errors. No bytes beyond checked lengths are ever delivered.
   Call end_file only after the source's computed CRC has been compared. */
FARResult FARReplayStream(FARStreamPlan *plan,unsigned chunkBytes,const FSSnapshotSink *sink,
                          void *sinkContext,FARProgress cb,void *user,int *sinkErrno);
#ifdef __cplusplus
}
#endif
#endif
