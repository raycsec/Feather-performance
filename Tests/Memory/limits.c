#include "FeatherMemoryBudget.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    uint64_t threshold=UINT64_C(512)*1024*1024;
    FMBLimits low[]={FMBSelect(0,8,0),FMBSelect(threshold-1,8,0),FMBSelect(threshold,8,1),
                     FMBSelect(UINT64_MAX,1,0),FMBSelect(UINT64_MAX,0,0)};
    for(size_t i=0;i<sizeof(low)/sizeof(low[0]);i++) {
        assert(low[i].workers==1 && low[i].chunkBytes==64u*1024u);
    }
    FMBLimits high=FMBSelect(threshold,6,0), huge=FMBSelect(UINT64_MAX,256,0);
    assert(high.workers==2 && high.chunkBytes==256u*1024u);
    assert(huge.workers==2 && huge.chunkBytes==high.chunkBytes);
    assert(FMBIndependentCodecLimits(0,128,0).workers==1);
    assert(FMBIndependentCodecLimits(UINT64_MAX,128,1).workers==1);
    assert(FMBIndependentCodecLimits((1024u<<20)-1,6,0).workers==2);
    assert(FMBIndependentCodecLimits(1024u<<20,6,0).workers==4);
    assert(FMBIndependentCodecLimits(UINT64_MAX,5,0).workers==2);
    assert(FMBIndependentCodecLimits((UINT64_C(2048)<<20)-1,8,0).workers==4);
    assert(FMBIndependentCodecLimits(UINT64_C(2048)<<20,8,0).workers==6);
    assert(FMBIndependentCodecLimits(UINT64_MAX,256,0).workers==FAR_MAX_WORKERS);
    puts("PASS: unknown/low/threshold/pressure/single-core/headroom cap");
}
