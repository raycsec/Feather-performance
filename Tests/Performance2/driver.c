/* Functional performance driver only. All data-path calls use app production
 * implementations, not a separate emulator. Paths and generated fixture name
 * are owned by the companion script. */
#include "Stream/FARDirectCapture.h"
#include "FARStreamWriter.h"
#ifdef TEST_CANDIDATE_LIVE_LEASE
#include "FeatherArchiveIO.h"
static unsigned fixed_live_budget(void){return FEATHER_BENCH_WORKERS;}
#endif
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>

enum { CHUNK=65536, RESERVE=32*1024*1024, INDEX_BUDGET=8*1024*1024 };
struct usage { double wall,cpu; uint64_t rchar,wchar; long peak; };
static struct usage stamp(void){
    struct timespec t;struct rusage u;struct usage s={0};
    if(clock_gettime(CLOCK_MONOTONIC,&t)||getrusage(RUSAGE_SELF,&u))abort();
    s.wall=t.tv_sec+t.tv_nsec/1e9;
    s.cpu=u.ru_utime.tv_sec+u.ru_stime.tv_sec+(u.ru_utime.tv_usec+u.ru_stime.tv_usec)/1e6;
    s.peak=u.ru_maxrss;
#ifdef __APPLE__
    s.peak/=1024;
#elif defined(__linux__)
    /* ru_maxrss on Linux can retain a pre-exec Python fork peak. VmHWM
       measures this native executable's mapped process image after exec. */
    FILE *status=fopen("/proc/self/status","r");if(status){char line[180];long kb;
        while(fgets(line,sizeof(line),status))if(sscanf(line,"VmHWM: %ld kB",&kb)==1){s.peak=kb;break;}
        fclose(status);}
    FILE *f=fopen("/proc/self/io","r");if(f){char line[160];while(fgets(line,sizeof(line),f)){
        uint64_t n=0;if(sscanf(line,"rchar: %" SCNu64,&n)==1)s.rchar=n;
        else if(sscanf(line,"wchar: %" SCNu64,&n)==1)s.wchar=n;}fclose(f);}
#endif
    return s;
}
static void phase(const char *name,struct usage before){
    struct usage after=stamp();printf("{\"phase\":\"%s\",\"wall_s\":%.6f,\"cpu_s\":%.6f,\"native_maxrss_kib\":%ld,"
        "\"process_read_chars\":%" PRIu64 ",\"process_write_chars\":%" PRIu64 "}\n",name,
        after.wall-before.wall,after.cpu-before.cpu,after.peak,after.rchar-before.rchar,after.wchar-before.wchar);
    fflush(stdout);
}
struct bytes {size_t n;unsigned char data[32768];};
static int gather(void *ctx,const void *p,size_t n){struct bytes *b=ctx;if(n>sizeof(b->data)-b->n)return EFBIG;memcpy(b->data+b->n,p,n);b->n+=n;return 0;}
static void hex32(const unsigned char b[32],char out[65]){for(unsigned i=0;i<32;i++)snprintf(out+2*i,3,"%02x",b[i]);}
static uint64_t object_savings(FSSnapshotStats s){return s.logical_bytes>=s.new_payload_bytes?s.logical_bytes-s.new_payload_bytes:0;}
int main(int argc,char **argv){
    if(argc!=7)return 2;
    const char *mode=argv[1],*ipa=argv[2],*root=argv[3],*uuid=argv[4],*sealarg=argv[5],*extra=argv[6];
    char store[4096],stage[4096],app[4096],dest[4096];
    if(snprintf(store,sizeof(store),"%s/cas",root)>=(int)sizeof(store)||
       snprintf(stage,sizeof(stage),"%s/extraction",root)>=(int)sizeof(stage)||
       snprintf(app,sizeof(app),"%s/Payload/Bench.app",stage)>=(int)sizeof(app)||
       snprintf(dest,sizeof(dest),"%s/exported.ipa",root)>=(int)sizeof(dest))return 2;
    struct usage t;
    if(!strcmp(mode,"export")){
        struct bytes b={0};unsigned char digest[32];char hex[65]={0};t=stamp();
        int e=fs_snapshot_read_generation(store,uuid,sealarg,"Info.plist",sizeof(b.data),gather,NULL,&b);
        if(e||FAIDigestBytes(b.data,(uint32_t)b.n,digest))return 3;
        hex32(digest,hex);if(strcmp(extra,hex))return 4;
        phase("bounded_info_from_snapshot",t);
        t=stamp();
#ifdef TEST_CANDIDATE_LIVE_LEASE
        FARCodecLease *lease=NULL;unsigned granted=0;
        e=FARAcquireCodecBudget(FEATHER_BENCH_WORKERS,FEATHER_BENCH_WORKERS,fixed_live_budget,NULL,NULL,&lease,&granted);
        if(e||granted!=FEATHER_BENCH_WORKERS)return 14;
        e=FARWriteSnapshotIPAWithLease(store,uuid,sealarg,dest,-2,RESERVE,lease,NULL,NULL,NULL);
        FARReleaseCodecBudget(lease);
#elif defined(TEST_CANDIDATE_WORKER_API)
        e=FARWriteSnapshotIPAWithWorkers(store,uuid,sealarg,dest,-2,RESERVE,FEATHER_BENCH_WORKERS,NULL,NULL,NULL);
#else
        e=FARWriteSnapshotIPAForGeneration(store,uuid,sealarg,dest,-2,RESERVE,NULL,NULL,NULL);
#endif
        if(e){fprintf(stderr,"export errno=%d\n",e);return 5;}
        phase("snapshot_to_temporary_ipa",t);return 0;
    }
    int direct=!strcmp(mode,"direct");if(!direct&&strcmp(mode,"legacy"))return 2;
    uint8_t digest[32];uint64_t count=0;char hex[65]={0};t=stamp();
    FAIFile *pin=FAIOpen(ipa);if(!pin)return 6;
    if(FAIFingerprint(pin,digest,&count,CHUNK,NULL,NULL))return 7;
    hex32(digest,hex);if(strcmp(hex,extra))return 8;
    phase("pin_and_fingerprint_entire_original",t);
    FSSnapshotStats s={0};uint64_t index=0;
    if(direct){
        FARDirectCaptureResult result={0};t=stamp();
        FARResult rc=FARCaptureOriginal(pin,store,uuid,1,INDEX_BUDGET,CHUNK,RESERVE,NULL,NULL,&result);
        if(rc!=FAR_OK){fprintf(stderr,"direct result %d sink_errno %d abort_errno %d\n",rc,result.sink_errno,result.abort_errno);return 9;}
        phase("preflight_inflate_verify_and_commit_direct",t);
        s=result.snapshot;index=result.index_bytes;
    }else{
        if(mkdir(stage,0700))return 10;
        t=stamp();FARResult rc=FARExtractPinnedIPA(FAIDescriptor(pin),stage,RESERVE,2,CHUNK,NULL,NULL);
        if(rc!=FAR_OK){fprintf(stderr,"legacy extract %d\n",rc);return 11;}
        phase("preflight_and_extract_full_tree",t);
        t=stamp();int e=fs_snapshot_capture_policy(store,uuid,app,1,NULL,NULL,NULL,&s);
        if(e){fprintf(stderr,"capture %d\n",e);return 12;}
        phase("reread_tree_verify_and_commit",t);
    }
    if(!FAIUnchanged(pin))return 13;
    FAIClose(pin);
    printf("{\"snapshot\":\"%s\",\"archive_sha256\":\"%s\",\"archive_bytes\":%" PRIu64 ",\"logical_bytes\":%" PRIu64
        ",\"new_object_payload\":%" PRIu64 ",\"new_object_stored\":%" PRIu64 ",\"logical_reuse_bytes\":%" PRIu64
        ",\"manifest_bytes\":%" PRIu64 ",\"entries\":%" PRIu64 ",\"direct_index_bytes\":%" PRIu64 "}\n",
        s.manifest_sha256,hex,count,s.logical_bytes,s.new_payload_bytes,s.new_stored_bytes,object_savings(s),s.manifest_bytes,s.entries,index);
    return 0;
}
