#ifndef FEATHER_PORTABLE_PATH_KEY_H
#define FEATHER_PORTABLE_PATH_KEY_H
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "FPUCD15.h"

/* Portable comparison keys only. NEVER use these bytes as an archive member,
   pathname, signature input or display name. UCD 15.0.0 canonical caseless:
   NFD(toCasefold(NFD(component))). Each original component is <=255 bytes. */
enum { FP_COMPONENT_MAX=255, FP_KEY_MAX=1024 };
#define FP_COUNT(a) (sizeof(a)/sizeof((a)[0]))
static inline unsigned fp_range(const struct FPRange *r,size_t n,uint32_t cp) {
    size_t l=0;
    while(l<n){size_t m=l+(n-l)/2;if(r[m].hi<cp)l=m+1;else n=m;}
    return r[l].lo<=cp && cp<=r[l].hi ? r[l].value : 0;
}
static inline unsigned fp_property(const struct FPRange *r,size_t n,uint32_t cp) {
    return cp<=r[n-1].hi ? fp_range(r,n,cp) : 0;
}
static inline const struct FPMap *fp_lookup(uint32_t cp) {
    size_t l=0,h=FP_COUNT(fp_map);
    while(l<h){size_t m=l+(h-l)/2;if(fp_map[m].cp<cp)l=m+1;else h=m;}
    return l<FP_COUNT(fp_map)&&fp_map[l].cp==cp ? &fp_map[l] : NULL;
}
static inline int fp_decode(const unsigned char *p,size_t n,uint32_t *cp) {
    if(!n)return 0;
    unsigned c=p[0]; if(c<0x80){*cp=c;return 1;}
    unsigned count=c>=0xc2&&c<=0xdf?2:c>=0xe0&&c<=0xef?3:c>=0xf0&&c<=0xf4?4:0;
    if(!count||count>n)return 0;
    uint32_t v=c&(0x7fu>>count);
    for(unsigned i=1;i<count;i++){if((p[i]&0xc0)!=0x80)return 0;v=(v<<6)|(p[i]&63);}
    if((count==3&&v<0x800)||(count==4&&v<0x10000)||(v>=0xd800&&v<=0xdfff)||v>0x10ffff)return 0;
    *cp=v;return (int)count;
}
typedef struct { uint32_t cp[FP_KEY_MAX];uint8_t cc[FP_KEY_MAX];size_t n; } FPSequence;
static inline int fp_append(FPSequence *s,uint32_t cp) {
    if(s->n>=FP_KEY_MAX)return 0;
    uint8_t cc=(uint8_t)fp_property(fp_cc,FP_COUNT(fp_cc),cp);
    size_t i=s->n++;
    while(cc&&i&&s->cc[i-1]>cc){s->cp[i]=s->cp[i-1];s->cc[i]=s->cc[i-1];--i;}
    s->cp[i]=cp;s->cc[i]=cc;return 1;
}
static inline unsigned fp_encode(unsigned char *dst,uint32_t cp) {
    if(cp<0x80){dst[0]=(uint8_t)cp;return 1;}
    if(cp<0x800){dst[0]=(uint8_t)(0xc0|(cp>>6));dst[1]=(uint8_t)(0x80|(cp&63));return 2;}
    if(cp<0x10000){dst[0]=(uint8_t)(0xe0|(cp>>12));dst[1]=(uint8_t)(0x80|((cp>>6)&63));dst[2]=(uint8_t)(0x80|(cp&63));return 3;}
    dst[0]=(uint8_t)(0xf0|(cp>>18));dst[1]=(uint8_t)(0x80|((cp>>12)&63));
    dst[2]=(uint8_t)(0x80|((cp>>6)&63));dst[3]=(uint8_t)(0x80|(cp&63));return 4;
}
static inline int fp_shape(const char *p,size_t n) {
    return n && n<=FP_COMPONENT_MAX && p[n-1]!='.' && p[n-1]!=' ';
}
static inline unsigned fp_lower(unsigned c){return c>='A'&&c<='Z'?c+32:c;}
static inline int fp_ascii_ok(unsigned c) {return c>=32 && c<127 && c!='/' && c!=':' && c!='\\';}
/* Split slow path so ASCII-only directory walks need neither scalar buffers
   nor Unicode table searches. Bounds are independent of process locale. */
static __attribute__((noinline)) int fp_nonascii_key(const char *name,size_t n,char out[FP_KEY_MAX]) {
    FPSequence a,b; a.n=b.n=0;
    for(size_t i=0;i<n;){
        uint32_t cp;int k=fp_decode((const unsigned char*)name+i,n-i,&cp);if(!k)return 0;i+=(unsigned)k;
        if(cp<128 ? !fp_ascii_ok(cp) : fp_property(fp_forbidden,FP_COUNT(fp_forbidden),cp))return 0;
        if(cp>=0xac00&&cp<=0xd7a3){
            uint32_t h=cp-0xac00;
            if(!fp_append(&a,0x1100+h/588)||!fp_append(&a,0x1161+(h%588)/28)||
               (h%28&&!fp_append(&a,0x11a7+h%28)))return 0;
        }else {
            const struct FPMap *m=fp_lookup(cp);
            if(m&&m->nd){for(unsigned j=0;j<m->nd;j++)if(!fp_append(&a,fp_pool[m->decomp+j]))return 0;}
            else if(!fp_append(&a,cp))return 0;
        }
    }
    for(size_t i=0;i<a.n;i++){
        uint32_t cp=a.cp[i];const struct FPMap *m=fp_lookup(cp);
        if(m&&m->nf){for(unsigned j=0;j<m->nf;j++)if(!fp_append(&b,fp_pool[m->fold+j]))return 0;}
        else if(!fp_append(&b,cp))return 0;
    }
    size_t used=0;
    for(size_t i=0;i<b.n;i++){
        unsigned char bytes[4];unsigned k=fp_encode(bytes,b.cp[i]);if(k>=FP_KEY_MAX-used)return 0;
        memcpy(out+used,bytes,k);used+=k;
    }
    out[used]=0;return 1;
}
static inline int fp_key(const char *p,size_t n,char out[FP_KEY_MAX]) {
    if(!fp_shape(p,n))return 0;
    for(size_t i=0;i<n;i++){
        unsigned c=(unsigned char)p[i];
        if(c>=128)return fp_nonascii_key(p,n,out);
        if(!fp_ascii_ok(c))return 0;
        out[i]=(char)fp_lower(c);
    }
    out[n]=0;return 1;
}
#undef FP_COUNT
#endif
