// Production policy with a synthetic monotonic clock. No waiting for hours,
// socket traffic, permissions changes or install/OS claims.
#include "../../Feather/Backend/Server/FOTALease.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    const uint64_t n=30*UINT64_C(1024)*1024*1024, origin=12*FOTA_S;
    FOTALease l=FOTALeaseStart(origin,n);
    assert(l.runLength==123780); /* 30 GiB at 256 KiB/s + 15 min */
    assert(!FOTALeaseExpired(&l,origin+1799*FOTA_S));
    assert(!FOTALeasePrompt(&l,origin+1800*FOTA_S)); // suspense is not infinite
    assert(FOTALeasePrompt(&l,origin+1790*FOTA_S));
    assert(FOTALeasePrompt(&l,origin+1800*FOTA_S));
    assert(l.deadline==origin+(1790+900)*FOTA_S);
    assert(!FOTALeaseBeginBody(&l,l.deadline));
    const uint64_t begin=origin+(1790+800)*FOTA_S;
    assert(FOTALeaseBeginBody(&l,begin)); // real body starts, not a HEAD
    uint64_t hardEnd=l.deadline;
    // Nominal 4 MiB/s; 30 GiB needs 7,680 s. The original cut off at 1h.
    for(unsigned t=30;t<=7680;t+=30) {
        uint64_t now=begin+t*FOTA_S;
        assert(!FOTALeaseExpired(&l,now)); assert(FOTALeaseWrote(&l,now));
        assert(FOTALeaseBeginBody(&l,now)); assert(l.deadline==hardEnd);
    }
    assert(FOTALeaseFinish(&l,begin+7680*FOTA_S));
    assert(FOTALeaseWrote(&l,begin+7799*FOTA_S));
    assert(FOTALeaseFinish(&l,begin+7799*FOTA_S));
    assert(!FOTALeaseBeginBody(&l,begin+7800*FOTA_S));
    // Large partial transfers that stall still expire even during another
    // admission. A denied late write must never resurrect coverage.
    l=FOTALeaseStart(0,n);assert(FOTALeaseBeginBody(&l,FOTA_S));
    assert(FOTALeaseWrote(&l,101*FOTA_S));
    assert(FOTALeaseBeginBody(&l,280*FOTA_S));assert(l.last==101*FOTA_S);
    assert(!FOTALeaseWrote(&l,281*FOTA_S));assert(!FOTALeasePrompt(&l,281*FOTA_S));
    // Per-request limiter is still finite for repeated ranges/huge sources.
    l=FOTALeaseStart(0,UINT64_MAX);assert(l.runLength==172800);
    assert(FOTALeaseBeginBody(&l,0));l.last=l.deadline-FOTA_S;
    assert(FOTALeaseWrote(&l,l.deadline-1));assert(!FOTALeaseWrote(&l,l.deadline));
    l=FOTALeaseStart(0,17);assert(l.runLength==3600);
    l=FOTALeaseStart(UINT64_MAX-FOTA_S,n);assert(l.deadline==UINT64_MAX);
    assert(!FOTALeaseExpired(&l,UINT64_MAX-1));assert(FOTALeaseExpired(&l,UINT64_MAX));
    puts("PASS: bounded foreground, prompt, slow large active, stall, retry/drain, overflow and size cap");
}
