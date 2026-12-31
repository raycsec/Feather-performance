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
enum { FBP_EXPORT_BUCKETS=2048 };

static inline int fbp_screen(const unsigned char *s,size_t n){
    int uniform=1,narrow=1;
    for(size_t off=0;off+1024<=n;off+=4096){
        unsigned short hist[256]={0};unsigned pairs=0,used=0;
        for(size_t i=off;i<off+1024;i++){
            unsigned b=s[i];unsigned old=hist[b]++;pairs+=old;used+=!old;
        }
        uniform&=pairs<2330; narrow&=used<=48;
        if(!uniform&&!narrow)return 0;
    }
    return uniform?4:8;
}
static inline int fbp_classify(const unsigned char *s,size_t n,const unsigned char *dict,
                               size_t dictLen,uint64_t *seen){
    if(n<16384||!seen)return FBP_NORMAL;
    int width=fbp_screen(s,n);if(!width)return FBP_NORMAL;
    unsigned repeats=0,limit=(unsigned)(n/800);
    for(size_t i=0;i+(unsigned)width<=dictLen;i+=2){
        uint64_t v=fbp_word(dict+i,width);seen[fbp_hash(v)]=v;
    }
    for(size_t i=0;i+(unsigned)width<=n;i++){
        uint64_t v=fbp_word(s+i,width);unsigned j=fbp_hash(v);
        if(seen[j]==v && ++repeats>limit)return FBP_NORMAL;
        seen[j]=v;
    }
    return width==4?FBP_STORED:FBP_HUFFMAN;
}

/* Bounded export-lane classifier. Looking only at words starting with a
 * content byte, rather than a fixed stride, still recognizes a repeated
 * dictionary after a change in alignment. memchr skips uninteresting bytes.
 * Even if the chosen sample is unrepresentative it can affect only the
 * compression choice; input and CRC are processed in full. No state is
 * shared across lanes. The CAS storage policy above is unchanged. */
static inline int fbp_classify_export(const unsigned char *s,size_t n,const unsigned char *dict,
                                      size_t dictLen,uint64_t *seen){
    if(n<16384||!seen)return FBP_NORMAL;
    int width=fbp_screen(s,n);if(!width)return FBP_NORMAL;
    const unsigned char anchor=s[n/2];
    memset(seen,0,FBP_EXPORT_BUCKETS*sizeof(*seen));
    unsigned repeats=0,samples=0;
    for(int part=0;part<2;part++){
        const unsigned char *p=part?s:dict;size_t len=part?n:dictLen;
        if(len<(unsigned)width)continue;
        const unsigned char *end=p+len-width+1;
        while(p<end){
            p=memchr(p,anchor,(size_t)(end-p));if(!p)break;
            uint64_t v=fbp_word(p,width);unsigned j=fbp_hash(v)&(FBP_EXPORT_BUCKETS-1);
            if(part){
                samples++;
                if(seen[j]==v && ++repeats>=4)return FBP_NORMAL;
            }
            seen[j]=v;p++;
        }
    }
    if(samples<n/1024)return FBP_NORMAL;
    return width==4?FBP_STORED:FBP_HUFFMAN;
}
#endif
