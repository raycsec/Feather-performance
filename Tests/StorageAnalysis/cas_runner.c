/* Thin benchmark driver for the production CAS and ZIP API. Generated fixture only. */
#include "FeatherSnapshot.h"
#include "FARStreamWriter.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
static const char *version = "11111111-2222-4333-8444-555555555555";
struct Progress { int64_t done, total; int bad; };
static void tick(void *ctx, int64_t done, int64_t total) {
    struct Progress *p = ctx;
    if (done < p->done || done > total || (p->total && total != p->total)) p->bad=1;
    p->done=done; p->total=total;
}
int main(int argc,char **argv) {
    if (argc==4 && !strcmp(argv[1],"capture")) {
        FSSnapshotStats stats={0};
        return fs_snapshot(FS_CAPTURE,argv[2],version,argv[3],NULL,NULL,NULL,&stats) ? 1 : 0;
    }
    if (argc!=5 || strcmp(argv[1],"write")) return 2;
    struct Progress p={0}; struct rusage usage={0};
    int r=FARWriteSnapshotIPA(argv[2],version,argv[3],atoi(argv[4]),32u*1024u*1024u,NULL,tick,&p);
    if (getrusage(RUSAGE_SELF,&usage)) return 3;
    long kib=usage.ru_maxrss;
#ifdef __APPLE__
    kib /= 1024;
#elif __linux__
    FILE *f=fopen("/proc/self/status","r");
    char line[200];
    if (!f) return 3;
    while(fgets(line,sizeof(line),f)) if(sscanf(line,"VmHWM: %ld kB",&kib)==1) break;
    fclose(f);
#endif
    double cpu=usage.ru_utime.tv_sec+usage.ru_stime.tv_sec+(usage.ru_utime.tv_usec+usage.ru_stime.tv_usec)/1e6;
    printf("{\"result\":%d,\"progress_valid\":%s,\"image_peak_kib\":%ld,\"cpu_seconds\":%.6f}\n",
           r,!p.bad && p.total>0 && p.done==p.total?"true":"false",kib,cpu);
    return r ? 1 : 0;
}
