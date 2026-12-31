/* Bounded raw-DEFLATE packing for large members in adaptive mode.
 * One archive writer owns the ring; workers only write their slot. Independent
 * fragments end byte-aligned, so ordered concatenation is ONE RFC1951 stream,
 * not concatenated finished streams. Prior 32 KiB dictionary is preserved.
 * Explicit compression policies and serial/pressure modes stay on MiniZip. */
#ifndef FEATHER_DEFLATE_POOL_H
#define FEATHER_DEFLATE_POOL_H
#include <pthread.h>
#include <zlib.h>
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "../Compression/FARBlockPolicy.h"
#include "FARCRCBackend.h"

enum { FDP_BLOCK=256*1024, FDP_DICT=32768, FDP_MAX=6,
       FDP_OUT=FDP_BLOCK+FDP_BLOCK/16+256 };
typedef struct {
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t change;
    unsigned char *data, *out, *dictionary;
    uint64_t *seen;
    size_t len, dict, written;
    uLong crc;
    int pending, ready, quit, error;
} FDPSlot;
typedef struct {
    FDPSlot slots[FDP_MAX];
    unsigned count, read, write, queued;
    unsigned char tail[FDP_DICT];
    size_t tailLen;
    uint64_t size;
    uLong crc;
    int disabled;
} FDPool;
typedef int (*FDPWrite)(void *,const unsigned char *,size_t);

static void *fdp_worker(void *arg) {
    FDPSlot *s=arg;
    pthread_mutex_lock(&s->lock);
    for (;;) {
        while (!s->pending && !s->quit) pthread_cond_wait(&s->change,&s->lock);
        if (s->quit) break;
        pthread_mutex_unlock(&s->lock);
        z_stream z={0};
        int mode=fbp_classify(s->data,s->len,s->dictionary,s->dict,s->seen);
        int error=0;
        if(mode==FBP_STORED) {
            /* These blocks already start on a byte boundary. RFC1951 stored
               blocks have an explicit LE16 length/complement pair and are
               byte aligned at the end; no zlib state is needed to emit them. */
            size_t at=0,used=0;
            while(at<s->len){
                size_t left=s->len-at;uint16_t n=(uint16_t)(left>65535?65535:left);
                unsigned char *h=s->out+used;uint16_t inv=(uint16_t)~n;
                h[0]=0;h[1]=(unsigned char)n;h[2]=(unsigned char)(n>>8);
                h[3]=(unsigned char)inv;h[4]=(unsigned char)(inv>>8);
                memcpy(h+5,s->data+at,n);at+=n;used+=5+n;
            }
            s->written=used;
        } else {
            int strategy=mode==FBP_HUFFMAN?Z_HUFFMAN_ONLY:Z_DEFAULT_STRATEGY;
            int rc=deflateInit2(&z,1,Z_DEFLATED,-MAX_WBITS,8,strategy);
            if(rc!=Z_OK)error=rc==Z_MEM_ERROR?ENOMEM:EIO;
            else {
                if(strategy==Z_DEFAULT_STRATEGY&&s->dict&&deflateSetDictionary(&z,s->dictionary,(uInt)s->dict)!=Z_OK)error=EIO;
                z.next_in=s->data;z.avail_in=(uInt)s->len;
                z.next_out=s->out;z.avail_out=FDP_OUT;
                if(!error&&(deflate(&z,Z_SYNC_FLUSH)!=Z_OK||z.avail_in||!z.avail_out))error=EIO;
                s->written=FDP_OUT-z.avail_out;
                /* Z_DATA_ERROR is normal when ending a fragment without FINISH. */
                deflateEnd(&z);
            }
        }
        s->crc=far_crc32_block(s->data,(unsigned)s->len);
        pthread_mutex_lock(&s->lock);
        s->error=error;s->pending=0;s->ready=1;pthread_cond_signal(&s->change);
    }
    pthread_mutex_unlock(&s->lock);
    return NULL;
}
static void fdp_retire_suffix(FDPool *p,unsigned keep) {
    for (unsigned i=keep;i<p->count;i++) {
        FDPSlot *s=&p->slots[i];pthread_mutex_lock(&s->lock);
        s->quit=1;pthread_cond_signal(&s->change);pthread_mutex_unlock(&s->lock);
    }
    for(unsigned i=keep;i<p->count;i++){
        FDPSlot *s=&p->slots[i];pthread_join(s->thread,NULL);
        pthread_cond_destroy(&s->change);pthread_mutex_destroy(&s->lock);
        free(s->data);free(s->out);free(s->dictionary);free(s->seen);
        memset(s,0,sizeof(*s));
    }
    p->count=keep;
}
static void fdp_destroy(FDPool *p) { fdp_retire_suffix(p,0); }
/* Called before opening the raw ZIP member. Partial allocation/thread failure
   therefore falls back to the serial writer without affecting output. */
static int fdp_open(FDPool *p,unsigned n) {
    if(n<2||p->disabled)return 0;
    if(!p->count) {
        if(n>FDP_MAX)n=FDP_MAX;
        for(unsigned i=0;i<n;i++){
            FDPSlot *s=&p->slots[i];
            s->data=malloc(FDP_BLOCK);s->out=malloc(FDP_OUT);s->dictionary=malloc(FDP_DICT);s->seen=calloc(FBP_BUCKETS,sizeof(*s->seen));
            if(s->data&&s->out&&s->dictionary&&pthread_mutex_init(&s->lock,NULL)==0){
                if(pthread_cond_init(&s->change,NULL)==0){
                    if(pthread_create(&s->thread,NULL,fdp_worker,s)==0){p->count++;continue;}
                    pthread_cond_destroy(&s->change);
                }
                pthread_mutex_destroy(&s->lock);
            }
            free(s->data);free(s->out);free(s->dictionary);free(s->seen);fdp_destroy(p);p->disabled=1;return 0;
        }
    }
    p->read=p->write=p->queued=0;p->tailLen=0;p->size=0;p->crc=0;
    return 1;
}
static int fdp_drain(FDPool *p,FDPWrite emit,void *ctx){
    FDPSlot *s=&p->slots[p->read];pthread_mutex_lock(&s->lock);
    while(!s->ready)pthread_cond_wait(&s->change,&s->lock);
    int e=s->error;s->ready=0;pthread_mutex_unlock(&s->lock);
    if(!e)e=emit(ctx,s->out,s->written);
    if(e)return e;
    p->crc=crc32_combine(p->crc,s->crc,(z_off_t)s->len);
    p->size+=s->len;s->len=0;p->read=(p->read+1)%p->count;p->queued--;return 0;
}
/* Only the writer owns the ring. Drain COMPLETE queued fragments in order;
   a non-submitted suffix, if present, lives at write. Move just that suffix,
   not the history/CRC/size. No final block is emitted and no bytes replayed.
   On emit/codec error leave cleanup to fdp_destroy; never return capacity
   early or retry output which might have already reached MiniZip. */
static inline int fdp_shrink(FDPool *p,unsigned keep,FDPWrite emit,void *ctx) {
    if (!keep || keep>=p->count) return 0;
    while (p->queued) {int e=fdp_drain(p,emit,ctx);if (e) return e;}
    if (p->write!=0) {
        FDPSlot *tail=&p->slots[p->write],*first=&p->slots[0];
        if (tail->len) memcpy(first->data,tail->data,tail->len);
        first->len=tail->len;tail->len=0;
    }
    p->read=p->write=0;
    fdp_retire_suffix(p,keep);
    return 0;
}
static void fdp_submit(FDPool *p){
    FDPSlot *s=&p->slots[p->write];
    s->dict=p->tailLen;if(s->dict)memcpy(s->dictionary,p->tail,s->dict);
    p->tailLen=s->len<FDP_DICT?s->len:FDP_DICT;
    memcpy(p->tail,s->data+s->len-p->tailLen,p->tailLen);
    pthread_mutex_lock(&s->lock);s->pending=1;pthread_cond_signal(&s->change);
    pthread_mutex_unlock(&s->lock);p->write=(p->write+1)%p->count;p->queued++;
}
static int fdp_feed(FDPool *p,const unsigned char *src,size_t len,FDPWrite emit,void *ctx){
    while(len){
        if(p->queued==p->count){int e=fdp_drain(p,emit,ctx);if(e)return e;}
        FDPSlot *s=&p->slots[p->write];size_t n=FDP_BLOCK-s->len;if(n>len)n=len;
        memcpy(s->data+s->len,src,n);s->len+=n;src+=n;len-=n;
        if(s->len==FDP_BLOCK)fdp_submit(p);
    }
    return 0;
}
static int fdp_finish(FDPool *p,FDPWrite emit,void *ctx){
    if(p->queued!=p->count&&p->slots[p->write].len)fdp_submit(p);
    while(p->queued){int e=fdp_drain(p,emit,ctx);if(e)return e;}
    /* Last empty fixed-Huffman block only. All previous fragments used
       Z_SYNC_FLUSH, BFINAL=0, and are already byte-aligned. */
    const unsigned char finalBlock[]={3,0};return emit(ctx,finalBlock,sizeof(finalBlock));
}
#endif
