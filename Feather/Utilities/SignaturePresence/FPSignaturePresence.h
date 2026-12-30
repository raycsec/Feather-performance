#ifndef FP_SIGNATURE_PRESENCE_H
#define FP_SIGNATURE_PRESENCE_H
#include <stdint.h>
#include <stddef.h>
/* Read-only structural inspection; never a trust or integrity decision.
   Callback returns zero after filling exactly count bytes, positive errno on
   failure. At most 32 windows of 32 KiB, no full executable reconstruction. */
typedef int (*FPReadWindow)(void *context,uint64_t offset,void *buffer,size_t count);
enum { FP_SIG_UNCERTAIN=-1, FP_SIG_NOT_CANDIDATE=0, FP_SIG_CANDIDATE=1 };
int fp_probe_signature(uint64_t file_size, FPReadWindow read_window,void *context);
int fp_embedded_signature_present(const char *executable);
#endif
