/* Private, in-process lease. The writer has a single owner; it may query or
   retire capacity only from its coordinator thread, never from codec lanes.
   Function pointers keep the explicit-width C writer usable without the app
   gate. Never copy or persist a lease, or release it while the writer runs. */
#ifndef FAR_CODEC_LEASE_IMPL_H
#define FAR_CODEC_LEASE_IMPL_H
struct FARLease {
    unsigned slots, ceiling;
    struct FARLease *next;
    unsigned (*live)(void);
    unsigned (*target)(struct FARLease *);
    void (*retire)(struct FARLease *,unsigned keep);
};
#endif
