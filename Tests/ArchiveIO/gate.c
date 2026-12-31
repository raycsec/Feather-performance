/* Exercise the actual process-wide native lease, not a model. The holder takes
   all slots. Waiters report after ENQUEUE, so ordering is not timing-based. */
#include "FeatherArchiveIO.h"
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <sched.h>
struct Job { int id; atomic_int queued,stop; int result; };
static atomic_int step;
static int32_t wait_tick(void *c,uint64_t done,uint64_t total) {
    assert(done==0 && total==0);
    struct Job *j=c;atomic_store(&j->queued,1);return atomic_load(&j->stop);
}
static void *run(void *arg) {
    struct Job *j=arg;unsigned got=0;FARCodecLease *lease=NULL;
    j->result=FARAcquireCodecBudget(999,1,NULL,wait_tick,j,&lease,&got);
    if (j->result==ECANCELED) {assert(!lease && !got);return NULL;}
    assert(!j->result && got==1 && lease);
    assert(atomic_fetch_add(&step,1)==j->id);
    FARReleaseCodecBudget(lease);return NULL;
}
int main(void) {
    FARCodecLease *hold=NULL;unsigned granted=0;
    assert(FARAcquireCodecBudget(999,999,NULL,NULL,NULL,&hold,&granted)==0 && granted==FAR_MAX_WORKERS);
    struct Job first={.id=0},skip={.id=-1},last={.id=1};
    struct Job *jobs[]={&first,&skip,&last};pthread_t t[3];
    for (int i=0;i<3;++i) {
        assert(!pthread_create(t+i,NULL,run,jobs[i]));
        while (!atomic_load(&jobs[i]->queued)) sched_yield();
    }
    atomic_store(&skip.stop,1);pthread_join(t[1],NULL);
    assert(skip.result==ECANCELED && atomic_load(&step)==0);
    FARReleaseCodecBudget(hold);
    pthread_join(t[0],NULL);pthread_join(t[2],NULL);
    assert(atomic_load(&step)==2);
    puts("PASS: six-slot ceiling, FIFO, queued cancellation and lease recovery");
}
