/* Private process-wide codec admission for staging extraction and ZIP export.
   Caller-owned FIFO nodes and a hard aggregate ceiling; no dispatch thread
   or detached worker is created by the gate. Never invoke observers locked. */
struct FARLease { unsigned slots, ceiling; struct FARLease *next; };
struct FARWait { struct FARWait *next; };
static pthread_mutex_t workersLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t workersAvailable = PTHREAD_COND_INITIALIZER;
static struct FARWait *firstWait, *lastWait;
static struct FARLease *activeLeases;
static unsigned occupied;

static unsigned clamp_workers(unsigned n) {
    return n < 1 ? 1 : n > FAR_MAX_WORKERS ? FAR_MAX_WORKERS : n;
}
static void dequeue_wait(struct FARWait *node) {
    struct FARWait **link=&firstWait, *previous=NULL;
    while (*link!=node) { previous=*link; link=&previous->next; }
    *link=node->next;
    if (lastWait==node) lastWait=previous;
    pthread_cond_broadcast(&workersAvailable);
}
static unsigned acquire_workers(struct FARLease *lease, unsigned wanted, unsigned ceiling,
                                FARWorkerCeiling live, FARProgress cb, void *ctx, uint64_t total) {
    struct FARWait node={0};
    pthread_mutex_lock(&workersLock);
    if (lastWait) lastWait->next=&node; else firstWait=&node;
    lastWait=&node;
    for (;;) {
        pthread_mutex_unlock(&workersLock);
        if (live) {
            unsigned sampled=clamp_workers(live());
            if (ceiling>sampled) ceiling=sampled;
        }
        int cancelled=cb && cb(ctx,0,total);
        struct timespec deadline;
        int clockError=clock_gettime(CLOCK_REALTIME,&deadline);
        pthread_mutex_lock(&workersLock);
        if (cancelled || clockError) { dequeue_wait(&node); pthread_mutex_unlock(&workersLock); return 0; }
        unsigned cap=ceiling;
        for (struct FARLease *a=activeLeases;a;a=a->next) if (cap>a->ceiling) cap=a->ceiling;
        if (firstWait==&node && occupied<cap) {
            unsigned room=cap-occupied;
            // Leave a share for an already waiting peer, but always make progress.
            if (node.next) room=(room+1)/2;
            unsigned n=room<wanted?room:wanted;
            dequeue_wait(&node);
            occupied+=n;
            lease->slots=n;lease->ceiling=ceiling;lease->next=activeLeases;activeLeases=lease;
            pthread_mutex_unlock(&workersLock); return n;
        }
        deadline.tv_nsec+=200000000;
        if (deadline.tv_nsec>=1000000000) { ++deadline.tv_sec; deadline.tv_nsec-=1000000000; }
        pthread_cond_timedwait(&workersAvailable,&workersLock,&deadline);
    }
}
static void reduce_ceiling(struct FARLease *lease,unsigned requested) {
    pthread_mutex_lock(&workersLock);
    if (requested<lease->ceiling) lease->ceiling=clamp_workers(requested);
    pthread_mutex_unlock(&workersLock);
}
static int yield_extra(struct FARLease *lease, unsigned id) {
    if (!id) return 0; // the caller always drains outstanding work
    pthread_mutex_lock(&workersLock);
    int yield=id>=lease->ceiling || firstWait!=NULL;
    pthread_mutex_unlock(&workersLock);
    return yield;
}
static void release_workers(struct FARLease *lease, unsigned n) {
    pthread_mutex_lock(&workersLock);
    occupied-=n; lease->slots-=n;
    if (!lease->slots) {
        struct FARLease **link=&activeLeases;
        while (*link!=lease) link=&(*link)->next;
        *link=lease->next;
    }
    pthread_cond_broadcast(&workersAvailable); pthread_mutex_unlock(&workersLock);
}
