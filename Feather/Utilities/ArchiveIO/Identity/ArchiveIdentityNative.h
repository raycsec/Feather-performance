#ifndef FEATHER_ARCHIVE_IDENTITY_NATIVE_H
#define FEATHER_ARCHIVE_IDENTITY_NATIVE_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct FAIFile FAIFile;
typedef int32_t (*FAIProgress)(void *context, uint64_t completed, uint64_t total);
FAIFile *FAIOpen(const char *path);
void FAIClose(FAIFile *file);
int32_t FAIDescriptor(const FAIFile *file);
int32_t FAIUnchanged(const FAIFile *file);
/* Returns 0 (complete), 1 (IO), 2 (cancelled), or 3 (source changed). */
int32_t FAIFingerprint(FAIFile *, uint8_t digest[32], uint64_t *byteCount,
                       uint32_t chunkBytes, FAIProgress progress, void *context);
/* Borrowed handles are serialized by ArchivePinnedSource. No caller may
 * supply this value: it comes exclusively from a successful WHOLE-file
 * FAIFingerprint on this same, still unchanged descriptor + pathname.
 * 0 = not recorded/stale; outputs are not populated in that case. */
int32_t FAIRecordedOriginal(const FAIFile *, uint8_t digest[32], uint64_t *byteCount);
int32_t FAIDigestBytes(const void *bytes, uint32_t length, uint8_t digest[32]);
/* Owned flock fd; -2 on contention and -1 on error. Never unlink a live shard. */
int32_t FAITryLock(const char *path);
void FAIUnlock(int32_t descriptor);
#ifdef __cplusplus
}
#endif
#endif
