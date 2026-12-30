// Each invocation is one native process with an empty CAS. No Python RSS in this measurement.
#include "FeatherSnapshot.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#include <time.h>
static const char *a="00000000-0000-4000-8000-000000000001",*b="00000000-0000-4000-8000-000000000002",
                  *c="00000000-0000-4000-8000-000000000003";
static double stamp(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return(double)t.tv_sec+t.tv_nsec*1e-9;}
int main(int argc,char **v){
    if(argc!=6)return 2;
    // A new child resets the inherited launcher high-water mark on Linux.
    pid_t child=fork();if(child<0)return 5;
    if(child){int status;if(waitpid(child,&status,0)!=child||!WIFEXITED(status))return 6;return WEXITSTATUS(status);}
    int enabled=atoi(v[1]),r;FSSnapshotStats cold,change,warm,read;
    double t0=stamp();
    if((r=fs_snapshot_capture_policy(v[2],a,v[3],enabled,NULL,NULL,NULL,&cold)))return r;
    double t1=stamp();
    if((r=fs_snapshot_capture_policy(v[2],b,v[4],enabled,NULL,NULL,NULL,&change)))return r;
    double t2=stamp();
    if((r=fs_snapshot_capture_policy(v[2],c,v[4],enabled?0:2,NULL,NULL,NULL,&warm)))return r;
    double t3=stamp();
    if((r=fs_snapshot(FS_RESTORE,v[2],c,v[5],NULL,NULL,NULL,&read)))return r;
    double t4=stamp();struct rusage usage;if(getrusage(RUSAGE_SELF,&usage))return 3;
    if(warm.new_payload_bytes||warm.new_stored_bytes)return 4;
    printf("{\"logical\":%" PRIu64 ",\"new_raw\":%" PRIu64 ",\"new_disk\":%" PRIu64
           ",\"changed_raw\":%" PRIu64 ",\"changed_disk\":%" PRIu64 ",\"hot_writes\":%" PRIu64
           ",\"first_s\":%.6f,\"variant_s\":%.6f,\"hot_s\":%.6f,\"restore_s\":%.6f,\"maxrss_bytes\":%" PRIu64 "}\n",
           cold.logical_bytes,cold.new_payload_bytes,cold.new_stored_bytes,change.new_payload_bytes,
           change.new_stored_bytes,warm.new_stored_bytes,t1-t0,t2-t1,t3-t2,t4-t3,
#ifdef __APPLE__
           (uint64_t)usage.ru_maxrss
#else
           (uint64_t)usage.ru_maxrss*1024
#endif
    );
    return 0;
}
