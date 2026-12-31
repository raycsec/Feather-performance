#ifndef FEATHER_OTA_WRITE_BUDGET_H
#define FEATHER_OTA_WRITE_BUDGET_H

#include <stdint.h>
#include "FOTALease.h"

/* One decision per acknowledged, ordered response-body write. This state belongs to
   the current response only. No thread, socket, retry, file offset, or OS grant here. */
enum { FOTA_MIN = 65536, FOTA_BASE = 131072, FOTA_MAX = 524288, FOTA_BULK = 4194304 };
typedef struct { uint32_t bytes, fast, cooldown; } FOTAWriteBudget;

static inline FOTAWriteBudget FOTAInitial(void) {
    FOTAWriteBudget b = {FOTA_BASE,0,0};
    return b;
}

/* Before allocating: small ranges preserve the original maximum. A bulk reader
   loses its wide allowance immediately on pressure/another active response. */
static inline uint32_t FOTANext(FOTAWriteBudget *b, uint64_t remaining, int bulk, int wide) {
    if (!bulk) { return remaining < FOTA_BASE ? (uint32_t)remaining : FOTA_BASE; }
    if (!wide) { b->bytes = FOTA_MIN; b->fast = 0; b->cooldown = 8; }
    return remaining < b->bytes ? (uint32_t)remaining : b->bytes;
}

/* Only the latency of writer.write returning on this very response. Neither
   network goodput nor confirmation that iOS received/installed anything. */
static inline void FOTAAcknowledge(FOTAWriteBudget *b, uint32_t actual, uint64_t nanoseconds) {
    if (nanoseconds >= UINT64_C(24000000)) {
        b->bytes = b->bytes > FOTA_MIN ? b->bytes / 2 : FOTA_MIN;
        b->fast = 0; b->cooldown = 8;
    } else if (b->cooldown) {
        b->cooldown--; b->fast = 0;
    } else if (nanoseconds > 0 && nanoseconds <= UINT64_C(4000000) && actual == b->bytes && b->bytes < FOTA_MAX) {
        if (++b->fast >= 3) { b->bytes *= 2; b->fast = 0; }
    } else { b->fast = 0; }
}
#endif
