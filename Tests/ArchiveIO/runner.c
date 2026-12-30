#include "FeatherArchiveIO.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>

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

int main(int argc, char **argv) {
    if (argc < 4 || (strcmp(argv[1], "extract") && strcmp(argv[1], "write"))) {
        fprintf(stderr,"usage: runner extract source.ipa EMPTY-DIR | write SOURCE.app NEW.ipa [compression -1..9]\n");
        return 2;
    }
    struct Probe p = {0}; p.cancelAfter = opt("FEATHER_CANCEL_AFTER_BYTES");
    FARResult r = !strcmp(argv[1],"extract")
        ? FARExtractIPA(argv[2], argv[3], opt("FEATHER_TEST_LIMIT_BYTES"), opt("FEATHER_TEST_RESERVE_BYTES"), observe, &p)
        : FARWriteIPA(argv[2], argv[3], argc == 5 ? atoi(argv[4]) : -1, opt("FEATHER_TEST_RESERVE_BYTES"), observe, &p);
    struct rusage usage = {0};
    getrusage(RUSAGE_SELF, &usage);
    int64_t peak = usage.ru_maxrss;
#ifdef __APPLE__
    peak /= 1024;
#endif
    printf("{\"peak_rss_kib\":%" PRId64 ",\"result\":%d,\"done\":%" PRIu64 ",\"total\":%" PRIu64 ",\"calls\":%" PRIu64 ",\"progress_valid\":%s}\n",
           peak,(int)r,p.done,p.total,p.calls,p.bad ? "false" : "true");
    return r == FAR_OK && !p.bad ? 0 : 1;
}
