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
       FDP_HEAD=32*1024, FDP_OUT=FDP_BLOCK+FDP_BLOCK/16+256 };
typedef struct {
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t change;
    unsigned char *data, *out, *dictionary, *spill;
    uint64_t *seen;
    size_t len, dict, headLen, bodyLen, spillLen;
    uLong crc;
    int pending, ready, quit, error, stored;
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

/* Emit into a small prefix, then into only ALREADY-CONSUMED bytes of our
 * private input slot. The offered input [next_in, next_in + avail_in) and
 * output never overlap. Zlib retains its own dictionary. The caller saved
 * the raw CRC and the next lane's history before touching consumed bytes.
 * An unusual encoder that exhausts this gap gets one bounded spill rather
 * than overwriting unread bytes. Final output may have up to three spans. */
static int fdp_encode(FDPSlot *s,int strategy) {
    z_stream z={0};
    int rc=deflateInit2(&z,1,Z_DEFLATED,-MAX_WBITS,7,strategy);
    if(rc!=Z_OK)return rc==Z_MEM_ERROR?ENOMEM:EIO;
    int e=0;
    if(strategy==Z_DEFAULT_STRATEGY && s->dict &&
       deflateSetDictionary(&z,s->dictionary,(uInt)s->dict)!=Z_OK)e=EIO;
    z.next_in=s->data;z.avail_in=(uInt)s->len;
    while(!e){
        /* Use avail_in rather than total_in: deflateSetDictionary can put
         * dictionary bytes in total_in even though they aren't slot bytes. */
        size_t used=s->headLen+s->bodyLen+s->spillLen,consumed=s->len-z.avail_in;
        if(used>=FDP_OUT){e=EOVERFLOW;break;}
        size_t cap,*field;
        if(s->headLen<FDP_HEAD){
            cap=FDP_HEAD-s->headLen;field=&s->headLen;z.next_out=s->out+s->headLen;
        }else if(!s->spill && consumed>s->bodyLen){
            cap=consumed-s->bodyLen;field=&s->bodyLen;z.next_out=s->data+s->bodyLen;
        }else{
            /* Once spilling, never alternate source regions: preserve order. */
            cap=FDP_OUT-used;field=&s->spillLen;
            if(!s->spill && !(s->spill=malloc(cap))){e=ENOMEM;break;}
            z.next_out=s->spill+s->spillLen;
        }
        if(cap>FDP_OUT-used)cap=FDP_OUT-used;
        z.avail_out=(uInt)cap;
        if(deflate(&z,Z_SYNC_FLUSH)!=Z_OK){e=EIO;break;}
        *field+=cap-z.avail_out;
        if(!z.avail_in && z.avail_out)break;
    }
    /* Z_DATA_ERROR is normal when ending an intentionally nonfinal fragment. */
    deflateEnd(&z);return e;
}
static void *fdp_worker(void *arg) {
    FDPSlot *s=arg;
    pthread_mutex_lock(&s->lock);
    for (;;) {
        while (!s->pending && !s->quit) pthread_cond_wait(&s->change,&s->lock);
        if (s->quit) break;
        pthread_mutex_unlock(&s->lock);
        int mode=fbp_classify_export(s->data,s->len,s->dictionary,s->dict,s->seen);
        s->stored=mode==FBP_STORED;
        s->headLen=s->bodyLen=s->spillLen=0;
        s->crc=far_crc32_block(s->data,(unsigned)s->len);
        int error=s->stored?0:fdp_encode(s,mode==FBP_HUFFMAN?Z_HUFFMAN_ONLY:Z_DEFAULT_STRATEGY);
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
        free(s->spill);free(s->data);free(s->out);free(s->dictionary);free(s->seen);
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
            s->data=malloc(FDP_BLOCK);s->out=malloc(FDP_HEAD);s->dictionary=malloc(FDP_DICT);s->seen=calloc(FBP_EXPORT_BUCKETS,sizeof(*s->seen));
            if(s->data&&s->out&&s->dictionary&&pthread_mutex_init(&s->lock,NULL)==0){
                if(pthread_cond_init(&s->change,NULL)==0){
                    if(pthread_create(&s->thread,NULL,fdp_worker,s)==0){p->count++;continue;}
                    pthread_cond_destroy(&s->change);
                }
                pthread_mutex_destroy(&s->lock);
            }
            free(s->spill);free(s->data);free(s->out);free(s->dictionary);free(s->seen);fdp_destroy(p);p->disabled=1;return 0;
        }
    }
    p->read=p->write=p->queued=0;p->tailLen=0;p->size=0;p->crc=0;
    return 1;
}
static int fdp_drain(FDPool *p,FDPWrite emit,void *ctx){
    FDPSlot *s=&p->slots[p->read];pthread_mutex_lock(&s->lock);
    while(!s->ready)pthread_cond_wait(&s->change,&s->lock);
    int e=s->error;s->ready=0;pthread_mutex_unlock(&s->lock);
    if(!e && s->stored){
        /* BFINAL=0 STORE fragments. The already validated input is written
         * directly; no duplicate per-lane payload just to insert headers. */
        for(size_t pos=0;pos<s->len && !e;){
            size_t left=s->len-pos;
            uint16_t n=(uint16_t)(left>65535?65535:left),inv=(uint16_t)~n;
            unsigned char h[]={0,(unsigned char)n,(unsigned char)(n>>8),
                               (unsigned char)inv,(unsigned char)(inv>>8)};
            e=emit(ctx,h,sizeof(h));if(!e)e=emit(ctx,s->data+pos,n);pos+=n;
        }
    }else if(!e){
        if(s->headLen)e=emit(ctx,s->out,s->headLen);
        if(!e && s->bodyLen)e=emit(ctx,s->data,s->bodyLen);
        if(!e && s->spillLen)e=emit(ctx,s->spill,s->spillLen);
    }
    free(s->spill);s->spill=NULL;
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
