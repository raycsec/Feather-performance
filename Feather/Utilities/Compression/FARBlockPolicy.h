#ifndef FEATHER_EXPORT_BLOCK_POLICY_H
#define FEATHER_EXPORT_BLOCK_POLICY_H
/* Choose an encoder for ONE verified <=256 KiB fragment, never infer the
 * rest of a file from its magic or initial bytes. Archive contents do not
 * depend on this size/speed choice. Explicit compression modes bypass it.
 * Histogram screens are cheap, actual repeated n-grams (also seeded from
 * the prior dictionary) distinguish opaque byte streams from LZ-friendly
 * executable/resources and repeated random dictionaries. */
#include <stdint.h>
#include <string.h>
enum { FBP_NORMAL, FBP_STORED, FBP_HUFFMAN, FBP_BUCKETS=32768 };
static inline uint64_t fbp_word(const unsigned char *s,int width){
    if(width==8){uint64_t x;memcpy(&x,s,8);return x;}
    uint32_t x;memcpy(&x,s,4);return x;
}
static inline unsigned fbp_hash(uint64_t v){
    return (unsigned)((v*UINT64_C(0x9e3779b97f4a7c15))>>49);
}
static int fbp_classify(const unsigned char *s,size_t n,const unsigned char *dict,
                        size_t dictLen,uint64_t *seen){
    if(n<16384||!seen)return FBP_NORMAL;
    int uniform=1,narrow=1;
    for(size_t off=0;off+1024<=n;off+=4096){
        unsigned short hist[256]={0};unsigned pairs=0,used=0;
        for(size_t i=off;i<off+1024;i++){
            unsigned b=s[i];unsigned old=hist[b]++;pairs+=old;used+=!old;
        }
        uniform&=pairs<2330; narrow&=used<=48;
        if(!uniform&&!narrow)return FBP_NORMAL;
    }
    int width=uniform?4:8;unsigned repeats=0,limit=(unsigned)(n/800);
    /* Keep stale keys from prior calls as well; this can conservatively
       select normal Deflate, not corrupt any bytes or reject an input. */
    for(size_t i=0;i+(unsigned)width<=dictLen;i+=2){
        uint64_t v=fbp_word(dict+i,width);seen[fbp_hash(v)]=v;
    }
    for(size_t i=0;i+(unsigned)width<=n;i++){
        uint64_t v=fbp_word(s+i,width);unsigned j=fbp_hash(v);
        if(seen[j]==v && ++repeats>limit)return FBP_NORMAL;
        seen[j]=v;
    }
    return uniform?FBP_STORED:FBP_HUFFMAN;
}
#endif
