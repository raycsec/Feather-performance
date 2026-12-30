/* Invoked in private temp space by the archive harness. Exercise both real buffer
   sizes, not just policy selection. Never opens a user IPA or needs entitlements. */
#include "FeatherArchiveIO.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

struct Counters { uint64_t previous, total, largest; };
static int32_t tick(void *opaque, uint64_t done, uint64_t total) {
    struct Counters *c = opaque;
    assert(done >= c->previous && done <= total);
    uint64_t n = done - c->previous;
    if (n > c->largest) c->largest = n;
    c->previous = done; c->total = total;
    return 0;
}
int main(int argc, char **argv) {
    assert(argc == 2 && chdir(argv[1]) == 0);
    assert(mkdir("Memory.app", 0700) == 0);
    FILE *f = fopen("Memory.app/Info.plist", "wb");
    assert(f && fputs("fixture\n", f) >= 0 && fclose(f) == 0);
    f = fopen("Memory.app/data", "wb");
    unsigned char block[4096];
    for (size_t j = 0; j < sizeof(block); j++) block[j] = (unsigned char)(j % 251 + 1);
    for (unsigned i = 0; i < 1024; i++) assert(fwrite(block, 1, sizeof(block), f) == sizeof(block));
    assert(fclose(f) == 0);
    char cwd[4096], app[4200], ipa[4200], dst[4200];
    assert(getcwd(cwd, sizeof(cwd)));
    snprintf(app, sizeof(app), "%s/Memory.app", cwd);
    for (unsigned i = 0; i < 2; i++) {
        FMBLimits lim = FMBSelect(i ? UINT64_MAX : 0, 8, 0);
        snprintf(ipa, sizeof(ipa), "%s/fixture-%u.ipa", cwd, i);
        snprintf(dst, sizeof(dst), "%s/unpack-%u", cwd, i);
        assert(mkdir(dst, 0700) == 0);
        struct Counters w = {0}, r = {0};
        FARExtractionStats stats = {0};
        assert(FARWriteIPAWithBudget(app,ipa,0,0,lim.chunkBytes,tick,&w) == FAR_OK);
        assert(FARExtractIPAWithBudget(ipa,dst,0,0,lim.workers,lim.chunkBytes,&stats,tick,&r) == FAR_OK);
        assert(w.total == (4u << 20) + 8 && r.total == w.total && r.previous == w.previous);
        assert(w.largest == lim.chunkBytes && r.largest == lim.chunkBytes && stats.workerCount <= lim.workers);
    }
    puts("PASS: production reader and writer + identical counters at both memory budgets");
    return 0;
}
