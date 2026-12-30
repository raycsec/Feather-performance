#ifndef FEATHER_MEMORY_BUDGET_H
#define FEATHER_MEMORY_BUDGET_H
#include <stdint.h>
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_IOS && !TARGET_OS_SIMULATOR
#include <os/proc.h>
#endif
#endif

typedef struct { uint32_t workers, chunkBytes; } FMBLimits;

/* Snapshot only: never infer a grant, headroom or RAM size from entitlements.
   Large ZIP offsets have no bearing on the size of a streaming buffer. */
static inline uint64_t FMBAvailableBytes(void) {
#if defined(__APPLE__) && TARGET_OS_IOS && !TARGET_OS_SIMULATOR
    return (uint64_t)os_proc_available_memory();
#else
    return 0; /* Unknown on portable tools, simulators and unsupported hosts. */
#endif
}
static inline FMBLimits FMBSelect(uint64_t available, uint32_t cores, int adverse) {
    FMBLimits limits = {1, 64u * 1024u};
    if (!adverse && cores >= 2 && available >= UINT64_C(512) * 1024 * 1024) {
        limits.workers = 2;
        limits.chunkBytes = 256u * 1024u;
    }
    return limits;
}
#endif
