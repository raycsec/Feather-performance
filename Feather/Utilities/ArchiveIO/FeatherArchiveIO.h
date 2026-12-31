#ifndef FEATHER_ARCHIVE_IO_H
#define FEATHER_ARCHIVE_IO_H

#include <stdint.h>
#include "FeatherMemoryBudget.h"
#include "Identity/ArchiveIdentityNative.h"

#ifdef __cplusplus
extern "C" {
#endif

/* A zero total means "scanning" (not a percentage). Return nonzero to stop.
   All byte counts are logical uncompressed bytes of Payload/ only. */
typedef int32_t (*FARProgress)(void *context, uint64_t completed, uint64_t total);

typedef enum {
    FAR_OK = 0,
    FAR_INVALID_ARCHIVE,
    FAR_INVALID_PATH,
    FAR_UNSUPPORTED,
    FAR_LIMIT,
    FAR_DISK_SPACE,
    FAR_IO,
    FAR_INTEGRITY,
    FAR_CANCELLED,
    FAR_NO_APP, FAR_MULTIPLE_APPS = 10, FAR_MISSING_INFO = 11, FAR_LAYOUT = 12,
    FAR_PREFLIGHT_SPACE = 13, FAR_INVALID_INFO = 14, FAR_STREAM_FALLBACK = 15
} FARResult;

/* Probe one selected regular file; reads central directory + <=4 MiB Info.plist only.
   Parser must return one NUL-terminated safe executable basename. Not signature/trust validation. */
typedef int32_t (*FARInfoProbe)(void *,const uint8_t *,uint32_t,char *,uint32_t);
FARResult FARProbeDocument(int fd,FARInfoProbe parse,void *context,FARProgress stop);

/* Workspace must be private, new, empty and owned by caller; never point
   destination at an existing library. Caller removes it on any error.
   maxBytes = explicit logical output limit (0 = use disk budget only).
   No writes to source. No network, shell, external process or key handling. */
FARResult FARExtractIPA(const char *source, const char *workspace, uint64_t maxBytes,
                        uint64_t reserveBytes, FARProgress progress, void *context);

typedef struct { unsigned workerCount; uint64_t workerBytes[FAR_MAX_WORKERS]; } FARExtractionStats;
/* 0 retains the legacy two-slot ceiling. Explicit widths are clamped to
   FAR_MAX_WORKERS; capacity is shared with other staging readers/writers.
   No individual DEFLATE stream is split. */
FARResult FARExtractIPAWithOptions(const char *source, const char *workspace, uint64_t maxBytes,
                                   uint64_t reserveBytes, unsigned maxWorkers, FARExtractionStats *stats,
                                   FARProgress progress, void *context);

/* Per-operation bounds: accepts 64 KiB or 256 KiB; unknown values fail.
   Legacy callers retain their existing, bounded default. */
FARResult FARExtractIPAWithBudget(const char *source, const char *workspace, uint64_t maxBytes,
                                  uint64_t reserveBytes, unsigned maxWorkers, unsigned chunkBytes,
                                  FARExtractionStats *stats, FARProgress progress, void *context);
FARResult FARExtractPinnedIPA(int fd, const char *workspace, uint64_t reserve, unsigned workers,
                              unsigned chunkBytes, FARProgress cb, void *context);
/* Optional live ceiling, re-sampled while queued and periodically on active
   work. Extra lanes retire between member ranges; they never abandon streams.
   No increase after admission. NULL uses only the caller's initial budget. */
typedef unsigned (*FARWorkerCeiling)(void);
/* The snapshot writer lives in a separate translation unit. Its wrapper
   acquires capacity here before starting codec work, releases after join.
   The live ceiling callback must remain valid until release: a leased writer
   can resample it and retire part of its grant. Nonzero POSIX error on
   cancellation/allocation failure; never publishes output itself. */
typedef struct FARLease FARCodecLease;
int FARAcquireCodecBudget(unsigned wanted,unsigned capacity,FARWorkerCeiling live,FARProgress stop,
                          void *ctx,FARCodecLease **out,unsigned *granted);
void FARReleaseCodecBudget(FARCodecLease *lease);
FARResult FARExtractPinnedAdaptive(int fd, const char *workspace, uint64_t reserve, unsigned workers,
                                  unsigned chunkBytes, FARWorkerCeiling ceiling, FARExtractionStats *stats,
                                  FARProgress cb, void *context);
FARResult FARExtractAdaptive(const char *source, const char *workspace, uint64_t maxBytes, uint64_t reserve,
                             unsigned workers, unsigned chunkBytes, FARWorkerCeiling ceiling,
                             FARExtractionStats *stats, FARProgress cb, void *context);
FARResult FARWriteIPAWithBudget(const char *app, const char *destination, int32_t compression,
                                uint64_t reserveBytes, unsigned chunkBytes, FARProgress progress, void *context);

/* Write Payload/<app basename> from the source tree without staging a copy.
   Publishes only a complete ZIP by no-clobber hardlink on the destination
   volume; use private, writable staging on the device. Compression: -1,0..9. */
FARResult FARWriteIPA(const char *app, const char *destination, int32_t compression,
                      uint64_t reserveBytes, FARProgress progress, void *context);

#ifdef __cplusplus
}
#endif
#endif
