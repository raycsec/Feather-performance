#include "Stream/FARDirectCapture.h"
#include <inttypes.h>
#include <errno.h>
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
struct obs {uint64_t done,total,cut,kill;int changed;const char *source;};
static int32_t watch(void *ctx,uint64_t d,uint64_t t){
    struct obs *s=ctx;if(d>s->done && s->source && !s->changed){
        struct stat st;if(!stat(s->source,&st))chmod(s->source,(st.st_mode&0777)^0200);
        s->changed=1;
    }
    if(d<s->done || (s->total && s->total!=t))abort();
    if(s->kill && d>=s->kill)raise(SIGKILL);
    s->done=d;s->total=t;return s->cut && d>=s->cut;
}
static uint64_t env(const char *key,uint64_t def){const char *v=getenv(key);return v?strtoull(v,NULL,10):def;}
int main(int argc,char **argv){
    if(argc<5)return 2;
    const char *kind=argv[1],*source=argv[2],*store=argv[3],*uuid=argv[4];
    if(!strcmp(kind,"restore")||!strcmp(kind,"validate")||!strcmp(kind,"exists")){
        FSSnapshotStats stats={0};int op=!strcmp(kind,"restore")?FS_RESTORE:!strcmp(kind,"validate")?FS_VALIDATE:FS_EXISTS;
        int err=fs_snapshot(op,store,uuid,op==FS_RESTORE?source:NULL,NULL,NULL,NULL,&stats);
        printf("{\"errno\":%d,\"seal\":\"%s\",\"entries\":%" PRIu64 "}\n",err,stats.manifest_sha256,stats.entries);
        return 0;
    }
    if(strcmp(kind,"capture"))return 2;
    FAIFile *pin=FAIOpen(source);if(!pin)return 3;
    uint64_t hashed=0;uint8_t sha[32],record[32];uint64_t recorded=0;
    if(FAIRecordedOriginal(pin,record,&recorded))return 4;
    if(env("FAR_HASH",0) && (FAIFingerprint(pin,sha,&hashed,64u<<10,NULL,NULL) ||
       !FAIRecordedOriginal(pin,record,&recorded) || recorded!=hashed || memcmp(sha,record,32)))return 5;
    FARDirectCaptureResult out={0};struct obs s={.cut=env("FAR_STOP",0),.kill=env("FAR_KILL",0),.source=env("FAR_MUTATE",0)?source:NULL};
    FARResult r=FARCaptureOriginal(pin,store,uuid,(int)env("FAR_ENCODING",0),env("FAR_BUDGET",32u<<20),64u<<10,env("FAR_RESERVE",0),watch,&s,&out);
    FAIClose(pin);
    printf("{\"r\":%d,\"sink\":%d,\"abort\":%d,\"commit\":%d,\"index\":%" PRIu64 ",\"done\":%" PRIu64
           ",\"hashed\":%" PRIu64 ",\"inflated\":%" PRIu64 ",\"resumed_bytes\":%" PRIu64 ",\"resumed_members\":%" PRIu64 ",\"total\":%" PRIu64 ",\"new_stored_bytes\":%" PRIu64 ",\"entries\":%" PRIu64 ",\"seal\":\"%s\",\"app\":\"%s\"}\n",
           r,out.sink_errno,out.abort_errno,out.commit_attempted,out.index_bytes,s.done,hashed,out.replay.inflated_bytes,out.replay.resumed_bytes,out.replay.resumed_members,s.total,out.snapshot.new_stored_bytes,out.snapshot.entries,
           out.snapshot.manifest_sha256,out.snapshot.app_name);
    return 0;
}
