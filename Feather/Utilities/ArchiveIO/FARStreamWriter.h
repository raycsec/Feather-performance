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
/* As above; an optional expected generation is compared against the actual
   verified replay digest BEFORE publication. Mismatch => ESTALE, no output. */
int FARWriteSnapshotIPAForGeneration(const char *store,const char *uuid,const char *generation,const char *destination,
                        int compression,uint64_t reserve,int (*cancelled)(void *),
                        void (*progress)(void *,int64_t,int64_t),void *context);
/* Adaptive ZIP only. Worker count is provided by the shared admission policy,
   and clamped at six; existing APIs remain serial. */
int FARWriteSnapshotIPAWithWorkers(const char *store,const char *uuid,const char *generation,const char *destination,
                        int compression,uint64_t reserve,unsigned workers,int (*cancelled)(void *),
                        void (*progress)(void *,int64_t,int64_t),void *context);
/* App path: caller exclusively holds the opaque admitted lease throughout
   the synchronous call and releases its remaining slots after return. May
   retire surplus workers even inside a single raw DEFLATE member. */
struct FARLease;
int FARWriteSnapshotIPAWithLease(const char *store,const char *uuid,const char *generation,const char *destination,
                        int compression,uint64_t reserve,struct FARLease *lease,int (*cancelled)(void *),
                        void (*progress)(void *,int64_t,int64_t),void *context);
/* Source MUST be the private Package.ipa workspace. Only Documents/Archives
   is an export target. No Files URL is ever accepted as a source or cleaned. */
int FARExportPrivateIPA(const char *workspace,const char *documents,const char *name,int exclusive,
                        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *context);
#ifdef __cplusplus
}
#endif
#endif
