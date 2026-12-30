#ifndef FEATHER_SNAPSHOT_ZIP_H
#define FEATHER_SNAPSHOT_ZIP_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Direct write from a leased immutable snapshot. A successful return is the
   only publication event. Destination must be new and in a private workspace
   outside the CAS. No source paths or unverified data enter the destination.
   compression: 0=stored, 1..9=deflate, -1=zlib default, -2=adaptive per file.
   The progress callback reports logical input bytes, not compressed size. */
int FARWriteSnapshotIPA(const char *store, const char *uuid, const char *destination,
                        int compression, uint64_t reserve,
                        int (*cancelled)(void *), void (*progress)(void *, int64_t, int64_t),
                        void *context);
#ifdef __cplusplus
}
#endif
#endif
