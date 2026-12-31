#include "FeatherArchiveIO.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <pthread.h>
#include <fcntl.h>
#include <unistd.h>

struct Probe { uint64_t done, total, calls, cancelAfter; int bad; };
static int32_t observe(void *context, uint64_t done, uint64_t total) {
    struct Probe *p = context;
    if (done > total || done < p->done || (p->total && total != p->total)) p->bad = 1;
    p->done = done; p->total = total; p->calls++;
    return (p->cancelAfter && done >= p->cancelAfter) || p->bad;
}
static uint64_t opt(const char *name) {
    const char *v = getenv(name);
    return v ? strtoull(v, NULL, 10) : 0;
}

struct Multi {
    const char *source, *dest;
    struct Probe probe;
    FARExtractionStats stats;
    FARResult result;
};
static void *same_process(void *arg) {
    struct Multi *m = arg;
    m->result = FARExtractIPAWithOptions(m->source,m->dest,0,0,FAR_MAX_WORKERS,&m->stats,observe,&m->probe);
    return NULL;
}
static int concurrent(int argc, char **argv) {
    if (argc!=7) return 2;
    struct Multi jobs[4] = {0};
    pthread_t threads[4];
    unsigned launched=0, complete=0, cancelled=0;
    for (unsigned i=0;i<4;i++) {
        jobs[i].source=argv[2]; jobs[i].dest=argv[3+i];
        if (i==2) jobs[i].probe.cancelAfter=2000000;
        if (pthread_create(threads+i,NULL,same_process,jobs+i)) break;
        ++launched;
    }
    for (unsigned i=0;i<launched;i++) {
        pthread_join(threads[i],NULL);
        if (jobs[i].probe.bad || jobs[i].stats.workerCount>FAR_MAX_WORKERS) return 1;
        if (i==2 && jobs[i].result==FAR_CANCELLED) ++cancelled;
        if (i!=2 && jobs[i].result==FAR_OK && jobs[i].probe.done==jobs[i].probe.total) ++complete;
    }
    printf("{\"complete\":%u,\"cancelled\":%u}\n",complete,cancelled);
    return complete==3 && cancelled==1 ? 0:1;
}
static unsigned ceiling_samples;
static unsigned lower_after_admission(void) {
    return ++ceiling_samples==1 ? FAR_MAX_WORKERS : 1;
}
int main(int argc, char **argv) {
    if (argc > 1 && !strcmp(argv[1],"concurrent")) return concurrent(argc,argv);
    if (argc < 4 || (strcmp(argv[1], "extract") && strcmp(argv[1],"extract-pinned") && strcmp(argv[1], "write"))) {
        fprintf(stderr,"usage: runner extract source.ipa EMPTY-DIR | write SOURCE.app NEW.ipa [compression -1..9]\n");
        return 2;
    }
    struct Probe p = {0}; p.cancelAfter = opt("FEATHER_CANCEL_AFTER_BYTES");
    FARExtractionStats stats = {0};
    FARResult r;
    if (!strcmp(argv[1],"extract-pinned")) {
        int fd=open(argv[2],O_RDONLY|O_CLOEXEC);
        if (fd<0) return 1;
        r=FARExtractPinnedAdaptive(fd,argv[3],opt("FEATHER_TEST_RESERVE_BYTES"),(unsigned)opt("FEATHER_TEST_WORKERS"),
            256u<<10,opt("FEATHER_TEST_DROP_BUDGET")?lower_after_admission:NULL,&stats,observe,&p);
        close(fd);
    } else if (!strcmp(argv[1],"extract")) {
        r=FARExtractIPAWithOptions(argv[2],argv[3],opt("FEATHER_TEST_LIMIT_BYTES"),opt("FEATHER_TEST_RESERVE_BYTES"),
                                   (unsigned)opt("FEATHER_TEST_WORKERS"),&stats,observe,&p);
    } else r=FARWriteIPA(argv[2],argv[3],argc==5?atoi(argv[4]):-1,opt("FEATHER_TEST_RESERVE_BYTES"),observe,&p);
    struct rusage usage = {0};
    getrusage(RUSAGE_SELF, &usage);
    int64_t peak = usage.ru_maxrss;
#ifdef __APPLE__
    peak /= 1024;
#endif
    int64_t imagePeak = peak;
#ifdef __linux__
    /* Linux ru_maxrss may include the pre-exec Python harness peak. VmHWM
       measures this executable image. Keep both readings in the evidence. */
    FILE *status=fopen("/proc/self/status","r");
    if(status){
        char line[256];
        while(fgets(line,sizeof(line),status)) if(sscanf(line,"VmHWM: %" SCNd64 " kB",&imagePeak)==1) break;
        fclose(status);
    }
#endif
    double cpuSeconds = (double)usage.ru_utime.tv_sec + usage.ru_utime.tv_usec/1000000.0 +
                        (double)usage.ru_stime.tv_sec + usage.ru_stime.tv_usec/1000000.0;
    printf("{\"worker_bytes\":[");
    for (unsigned i=0;i<stats.workerCount;++i) printf("%s%" PRIu64,i?",":"",stats.workerBytes[i]);
    printf("],\"ceiling_samples\":%u,",ceiling_samples);
    printf("\"image_peak_kib\":%" PRId64 ",\"cpu_seconds\":%.6f,\"workers\":%u,\"lane0_bytes\":%" PRIu64 ",\"lane1_bytes\":%" PRIu64 ",\"peak_rss_kib\":%" PRId64 ",\"result\":%d,\"done\":%" PRIu64 ",\"total\":%" PRIu64 ",\"calls\":%" PRIu64 ",\"progress_valid\":%s}\n",
           imagePeak,cpuSeconds,stats.workerCount,stats.workerBytes[0],stats.workerBytes[1],peak,(int)r,p.done,p.total,p.calls,p.bad ? "false" : "true");
    return r == FAR_OK && !p.bad ? 0 : 1;
}
