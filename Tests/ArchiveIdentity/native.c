#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include "FeatherArchiveIO.h"
#include <assert.h>
#include <inttypes.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

struct observation { uint64_t last,total,after; unsigned calls; };
static int32_t observe(void *ctx,uint64_t done,uint64_t total) {
    struct observation *o=ctx;
    assert(done>=o->last && done<=total);
    if(o->total)assert(o->total==total);
    o->total=total;o->last=done;++o->calls;
    return o->after && done>=o->after;
}
int main(int argc,char **argv){
    assert(argc==5);
    FAIFile *p=FAIOpen(argv[1]);assert(p);
    uint8_t d[32],saved[32];uint64_t n=0,recorded=0;struct observation obs={0};
    assert(!FAIRecordedOriginal(p,saved,&recorded));
    assert(!FAIFingerprint(p,d,&n,64u<<10,observe,&obs));
    assert(n==obs.last && n==obs.total && obs.calls>100);
    assert(FAIRecordedOriginal(p,saved,&recorded)&&recorded==n&&!memcmp(d,saved,32));
    char hex[65];
    for(int i=0;i<32;i++)snprintf(hex+2*i,3,"%02x",d[i]);
    assert(!strcmp(hex,argv[3]));
    struct observation cancel={.after=65536};
    assert(FAIFingerprint(p,d,&n,64u<<10,observe,&cancel)==2 && cancel.last==65536);
    assert(!FAIRecordedOriginal(p,saved,&recorded));
    // Read both native lanes on the same pinned fd without reopening by path.
    assert(FARExtractPinnedIPA(FAIDescriptor(p),argv[2],0,2,64u<<10,NULL,NULL)==FAR_OK);
    char txt[8192];snprintf(txt,sizeof(txt),"%s/Payload/Fixture.app/asset-3",argv[2]);
    int asset=open(txt,O_RDONLY); assert(asset>=0);
    char first[2]; assert(read(asset,first,2)==2 && first[0]=='X' && first[1]==3);
    close(asset); assert(FAIUnchanged(p)); FAIClose(p);
    // A process dies with its reservation. A new process may immediately win.
    pid_t child=fork(); assert(child>=0);
    if(!child){int lock=FAITryLock(argv[4]);_exit(lock>=0?0:1);}
    int status;assert(waitpid(child,&status,0)==child && WIFEXITED(status) && WEXITSTATUS(status)==0);
    int lock=FAITryLock(argv[4]);assert(lock>=0);assert(FAITryLock(argv[4])==-2);
    FAIUnlock(lock);lock=FAITryLock(argv[4]);assert(lock>=0);FAIUnlock(lock);
    printf("PASS: SHA-256 verified %" PRIu64 " bytes, 64 KiB cancellation, pinned two-lane decode, crash-released flock\n",n);
    return 0;
}
