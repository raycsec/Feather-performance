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
/* Best-effort, first observed plan fault only. Offsets are absolute in the
   original archive, never computed from central-relative positions (SFX).
   Member is present only for a fully validated archive-relative spelling
   that fits in full. Never a source URL or host filesystem path. */
typedef enum { FAR_ZIP_PART_NONE=0, FAR_ZIP_PART_CENTRAL, FAR_ZIP_PART_LOCAL, FAR_ZIP_PART_EXTRA } FARZipPart;
typedef struct { FARZipPart part; uint32_t has_offset; uint64_t offset; char member[256]; } FARPlanIssue;
FARResult FARPrepareStreamDetailed(int fd,uint64_t metadataBudget,FARProgress cb,void *user,
                                   FARStreamPlan **out,FARStreamPlanInfo *info,FARPlanIssue *issue);
void FARFreeStream(FARStreamPlan *plan);
typedef struct {
    uint64_t inflated_bytes, resumed_bytes, resumed_members;
} FARReplayStats;
/* Trusted immutable-CAS consumer only. A successful hit has already finished
 * the file after independently verifying SHA, exact length and CRC against a
 * sealed boundary bound to the current WHOLE original archive. Never register
 * this hook with a source path, ZIP CRC alone, or a partial source hash. */
typedef int (*FARResumeMember)(void *sinkContext,uint64_t normalizedOrdinal,uint32_t crc,int *restored);
FARResult FARReplayStreamWithResume(FARStreamPlan *plan,unsigned chunkBytes,const FSSnapshotSink *sink,
                          void *sinkContext,FARProgress cb,void *user,int *sinkErrno,
                          FARResumeMember resume,FARReplayStats *stats);
/* Synchronous single-owner replay; consumer errno is returned separately
   from producer errors. No bytes beyond checked lengths are ever delivered.
   Call end_file only after the source's computed CRC has been compared. */
FARResult FARReplayStream(FARStreamPlan *plan,unsigned chunkBytes,const FSSnapshotSink *sink,
                          void *sinkContext,FARProgress cb,void *user,int *sinkErrno);
#ifdef __cplusplus
}
#endif
#endif
