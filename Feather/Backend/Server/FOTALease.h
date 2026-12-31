#ifndef FEATHER_OTA_LEASE_H
#define FEATHER_OTA_LEASE_H
#include <stdint.h>

/*
 * Monotonic nanoseconds. A source lease is not an iOS background grant or
 * approval to install. All operations on a lease are serialized by OTAPayload.
 * Saturating arithmetic avoids overflow for large ZIP64 sizes or uptime.
 */
#define FOTA_S UINT64_C(1000000000)
enum { FOTA_WAIT_FRONT = 1800, FOTA_WAIT_OS = 900, FOTA_STALL = 180,
       FOTA_DRAIN = 120, FOTA_MIN_RUN = 3600, FOTA_MAX_RUN = 172800 };
enum { FOTA_PREPARED, FOTA_PROMPTED, FOTA_SENDING, FOTA_COMPLETED };
typedef struct { uint64_t deadline, last, runLength; unsigned phase; } FOTALease;
static inline uint64_t FOTADeadline(uint64_t now,uint64_t seconds) {
    uint64_t add=seconds*FOTA_S; /* bounded by FOTA_MAX_RUN */
    return now>UINT64_MAX-add ? UINT64_MAX : now+add;
}
static inline FOTALease FOTALeaseStart(uint64_t now,uint64_t size) {
    /* Budget at 256 KiB/s plus 15 min for Range recovery. This is only a
       finite retention ceiling, not a required data rate nor an ETA. */
    const uint64_t rate=UINT64_C(262144);
    uint64_t s=size/rate+(size%rate!=0)+FOTA_WAIT_OS;
    s=s<FOTA_MIN_RUN ? FOTA_MIN_RUN : s>FOTA_MAX_RUN ? FOTA_MAX_RUN : s;
    FOTALease v={FOTADeadline(now,FOTA_WAIT_FRONT),now,s,FOTA_PREPARED};
    return v;
}
static inline int FOTALeaseExpired(const FOTALease *v,uint64_t now) {
    if(now>=v->deadline) return 1;
    return v->phase==FOTA_SENDING && now>=v->last && now-v->last>=FOTA_STALL*FOTA_S;
}
/* A late foreground wake does not resurrect the lease. Repeated button events
   do not extend it. No HEAD, manifest request or admission changes deadlines. */
static inline int FOTALeasePrompt(FOTALease *v,uint64_t now) {
    if(FOTALeaseExpired(v,now)) return 0;
    if(v->phase==FOTA_PREPARED) {
        v->phase=FOTA_PROMPTED;v->deadline=FOTADeadline(now,FOTA_WAIT_OS);
    }
    return 1;
}
static inline int FOTALeaseBeginBody(FOTALease *v,uint64_t now) {
    if(FOTALeaseExpired(v,now)) return 0;
    if(v->phase==FOTA_PREPARED || v->phase==FOTA_PROMPTED) {
        v->phase=FOTA_SENDING;v->last=now;v->deadline=FOTADeadline(now,v->runLength);
    }
    return 1;
}
/* Only a successfully awaited positive-length body write counts. Retries are
   allowed during the hard run budget. A stalled write cannot revive itself. */
static inline int FOTALeaseWrote(FOTALease *v,uint64_t now) {
    if(FOTALeaseExpired(v,now)) return 0;
    if(v->phase==FOTA_SENDING) v->last=now;
    return 1;
}
static inline int FOTALeaseFinish(FOTALease *v,uint64_t now) {
    if(FOTALeaseExpired(v,now)) return 0;
    if(v->phase==FOTA_SENDING) {
        v->phase=FOTA_COMPLETED;v->deadline=FOTADeadline(now,FOTA_DRAIN);
    }
    return 1;
}
#endif
