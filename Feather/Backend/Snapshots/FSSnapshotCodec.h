// Private on-disk object representation only. Object identity is ALWAYS SHA256(raw).
// Call fsc_pack only for a missing digest; never migrate a previously committed inode.
#ifndef FEATHER_SNAPSHOT_CODEC_H
#define FEATHER_SNAPSHOT_CODEC_H
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#include "../../Utilities/Compression/FARBlockPolicy.h"

enum { FSC_MAX = 1024 * 1024, FSC_MIN = 8192, FSC_HDR = 52, FSC_WIN = 1024 };
static const uint8_t fsc_magic[8] = {'F','S','O','B','C','O','D','E'};
static inline uint32_t fsc_u32(const uint8_t *s) {
    return (uint32_t)s[0] | ((uint32_t)s[1] << 8) | ((uint32_t)s[2] << 16) | ((uint32_t)s[3] << 24);
}
static inline void fsc_w32(uint8_t *s, uint32_t x) {
    for (int i = 0; i < 4; ++i) s[i] = (uint8_t)(x >> (8 * i));
}
// Uniform compressed/media bytes rarely repeat many 4-byte terms or exhibit a
// concentrated byte histogram. Avoid starting a deflater or allocating a large
// buffer to *test* those blocks. False positives only cost a bounded trial.
static inline int fsc_promising_window(const uint8_t *s) {
    uint16_t counts[256] = {0};
    uint16_t last[256] = {0};
    uint32_t concentration = 0;
    unsigned repeated = 0;
    for (size_t i = 0; i < FSC_WIN; i++) concentration += counts[s[i]]++;
    if (concentration > 3200) return 1; // uniform expectation ~2046 pairs
    for (size_t i = 0; i + 4 <= FSC_WIN; i += 2) {
        uint32_t v = fsc_u32(s+i);
        unsigned at = (v * UINT32_C(2654435761)) >> 24;
        unsigned old = last[at]; last[at] = (uint16_t)(i+1);
        if (old && !memcmp(s+old-1, s+i, 4) && ++repeated >= 6) return 1;
    }
    return 0;
}
// Speed policy: unlike the wide screen, ordinary text skew alone is not
// enough. Require an extremely small alphabet or a majority of exact repeated
// aligned four-byte words within the window. No deflate trial on ambiguous data.
static inline int fsc_obvious_window(const uint8_t *s) {
    uint32_t alphabet[8]={0}; uint16_t last[256]={0};
    unsigned symbols=0,repeated=0;
    for(size_t i=0;i<FSC_WIN;i+=4) {
        uint32_t v=fsc_u32(s+i);
        unsigned at=(v*UINT32_C(2654435761))>>24;
        unsigned old=last[at]; last[at]=(uint16_t)(i+1);
        if(old && !memcmp(s+old-1,s+i,4) && ++repeated>=FSC_WIN/8) return 1;
        if(symbols<=8) for(unsigned j=0;j<4;++j) {
            unsigned c=s[i+j],group=c>>5; uint32_t bit=UINT32_C(1)<<(c&31);
            if(!(alphabet[group]&bit)){alphabet[group]|=bit;symbols++;}
        }
    }
    return symbols<=8;
}
static inline int fsc_obvious_repeat(const uint8_t *p,size_t n) {
    if(n<FSC_MIN || n>FSC_MAX) return 0;
    int first=fsc_obvious_window(p),middle=fsc_obvious_window(p+(n-FSC_WIN)/2);
    return first==middle ? first : fsc_obvious_window(p+n-FSC_WIN);
}
static inline int fsc_candidate(const uint8_t *p, size_t n) {
    if (n < FSC_MIN || n > FSC_MAX) return 0;
    unsigned votes = (unsigned)fsc_promising_window(p);
    votes += (unsigned)fsc_promising_window(p+(n-FSC_WIN)/2);
    votes += (unsigned)fsc_promising_window(p+n-FSC_WIN);
    return votes >= 2;
}
// Returns 1 with an owned malloc buffer on success, 0 to write unmodified raw.
// The caller may disable encoding per job without disabling existing reads.
static inline int fsc_pack(const uint8_t *p, size_t n, const uint8_t key[32], int enabled,
                           uint8_t **owned, size_t *disk_n) {
    *owned = NULL; *disk_n = n;
    if (!enabled || !fsc_candidate(p,n)) return 0;
    size_t cut = (n+7)/8;
    if (cut < 4096) cut = 4096;
    size_t cap = n-cut;
    uint8_t *out = (uint8_t *)malloc(cap);
    if (!out) return 0;
    uLongf used = (uLongf)(cap-FSC_HDR);
    /* Only try literal coding for a narrow alphabet which has few useful
       LZ matches. On short/general/repetitive content or pressure/OOM,
       retain the established compressor and the exact same FSOB + zlib ABI. */
    int strategy=Z_DEFAULT_STRATEGY;
    if(n>=128u*1024u){
        unsigned char counts[256]={0};unsigned usedSymbols=0;
        for(size_t i=0;i<1024;i++){unsigned b=p[i];if(!counts[b]){counts[b]=1;usedSymbols++;}}
        if(usedSymbols>=9 && usedSymbols<=48){
            uint64_t *seen=calloc(FBP_BUCKETS,sizeof(*seen));
            if(seen){
                if(fbp_classify(p,n,NULL,0,seen)==FBP_HUFFMAN)strategy=Z_HUFFMAN_ONLY;
                free(seen);
            }
        }
    }
    if(strategy==Z_HUFFMAN_ONLY){
        z_stream z={0};int ok=0;
        if(deflateInit2(&z,Z_BEST_SPEED,Z_DEFLATED,MAX_WBITS,8,strategy)==Z_OK){
            z.next_in=(Bytef *)p;z.avail_in=(uInt)n;
            z.next_out=out+FSC_HDR;z.avail_out=(uInt)used;
            if(deflate(&z,Z_FINISH)==Z_STREAM_END && !z.avail_in){used=z.total_out;ok=1;}
            deflateEnd(&z);
        }
        if(!ok){free(out);return 0;}
    } else if(compress2(out+FSC_HDR,&used,p,(uLong)n,Z_BEST_SPEED)!=Z_OK){
        free(out);return 0;
    }
    memcpy(out,fsc_magic,8); out[8]=1; out[9]=1; out[10]=0; out[11]=0;
    fsc_w32(out+12,(uint32_t)n); fsc_w32(out+16,(uint32_t)used); memcpy(out+20,key,32);
    *owned=out; *disk_n=FSC_HDR+(size_t)used;
    return 1;
}
typedef void (*fsc_digest_fn)(const void *,size_t,uint8_t[32]);
// block must have FSC_MAX capacity. On success (0) it contains *raw_n verified
// bytes; on failure *raw_n==0. Never hand partially decoded output to the caller.
static inline int fsc_unpack(uint8_t *block, size_t disk_n, const uint8_t key[32],
                             size_t *raw_n, fsc_digest_fn digest) {
    *raw_n=0;
    if (!disk_n || disk_n>FSC_MAX) return EBADMSG;
    int err=EBADMSG;
    if (disk_n>FSC_HDR && !memcmp(block,fsc_magic,8) && block[8]==1 && block[9]==1 &&
        !block[10] && !block[11] && !memcmp(key,block+20,32)) {
        uint32_t len=fsc_u32(block+12), body=fsc_u32(block+16);
        if (len<=FSC_MAX && len>disk_n && body==disk_n-FSC_HDR) {
            uint8_t *tmp=(uint8_t *)malloc(len);
            if (!tmp) err=ENOMEM;
            else {
                z_stream z; memset(&z,0,sizeof(z)); z.next_in=block+FSC_HDR;
                z.avail_in=body; z.next_out=tmp; z.avail_out=len;
                int r=inflateInit(&z);
                if (r==Z_OK) {
                    r=inflate(&z,Z_FINISH);
                    int exact=r==Z_STREAM_END && z.total_out==len && z.total_in==body;
                    int closed=inflateEnd(&z);
                    if (exact && closed==Z_OK) {
                        uint8_t hash[32]; digest(tmp,len,hash);
                        if (!memcmp(hash,key,32)) {
                            memcpy(block,tmp,len); free(tmp); *raw_n=len; return 0;
                        }
                    }
                }
                if (r==Z_MEM_ERROR) err=ENOMEM;
                free(tmp);
            }
        }
    }
    // There were no reserved magic prefixes in v0 raw data. Only the canonical
    // FULL disk byte hash can authorize a legacy read, even for a broken header.
    uint8_t hash[32]; digest(block,disk_n,hash);
    if (memcmp(hash,key,32)) return err;
    *raw_n=disk_n; return 0;
}
#endif
