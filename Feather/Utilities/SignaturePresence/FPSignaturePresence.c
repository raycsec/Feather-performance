/* Identify provisioned-signature candidates without loading or modifying code.
 * This is deliberately NOT a signature, trust, device or revocation validator.
 * Apple remains the installation authority. All reads are bounded. */
/* Darwin hides O_NOFOLLOW from its strict POSIX namespace. Request the
 * native declarations before *any* system header; never synthesize flags. */
#if defined(__APPLE__)
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE 1
#endif
#elif !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "FPSignaturePresence.h"
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <errno.h>
#include <string.h>

_Static_assert(O_NOFOLLOW != 0 && O_CLOEXEC != 0, "native safe-open flags are required");

static uint32_t word(const uint8_t *p,int be) {
    return be ? ((uint32_t)p[0]<<24 | (uint32_t)p[1]<<16 | (uint32_t)p[2]<<8 | p[3])
              : ((uint32_t)p[3]<<24 | (uint32_t)p[2]<<16 | (uint32_t)p[1]<<8 | p[0]);
}
static uint64_t wide(const uint8_t *p,int be) {
    return ((uint64_t)word(p+(be?0:4),be)<<32) | word(p+(be?4:0),be);
}
static int fits(uint64_t at,uint64_t n,uint64_t end) { return at<=end && n<=end-at; }
typedef struct {
    FPReadWindow read;void *ctx;uint64_t size,off;size_t length;unsigned budget;
    uint8_t buffer[32768];
} Reader;
static int fetch(Reader *r,uint64_t at,void *ptr,size_t len,uint64_t end) {
    if(!fits(at,len,end)||end>r->size)return 0;
    uint8_t *out=ptr;
    while(len){
        if(!r->length||at<r->off||at-r->off>=r->length){
            if(!r->budget)return 0;
            r->budget--;r->off=at-(at%sizeof(r->buffer));
            uint64_t remain=r->size-r->off;
            r->length=remain>sizeof(r->buffer)?sizeof(r->buffer):(size_t)remain;
            if(!r->length||r->read(r->ctx,r->off,r->buffer,r->length))return 0;
        }
        size_t offset=(size_t)(at-r->off),n=r->length-offset;
        if(n>len)n=len;
        memcpy(out,r->buffer+offset,n);out+=n;len-=n;at+=n;
    }
    return 1;
}
static int signed_blob(Reader *r,uint64_t at,uint64_t limit) {
    uint8_t h[12],idx[8],sub[8];
    if(!fetch(r,at,h,sizeof h,limit)||word(h,1)!=0xfade0cc0)return FP_SIG_UNCERTAIN;
    uint32_t total=word(h+4,1),count=word(h+8,1);
    if(!fits(at,total,limit)||total<12||!count||count>1024||count>(total-12)/8)return FP_SIG_UNCERTAIN;
    int cd=0,cms=0;
    for(uint32_t i=0;i<count;i++){
        if(!fetch(r,at+12+8ULL*i,idx,8,at+total))return FP_SIG_UNCERTAIN;
        uint32_t kind=word(idx,1),off=word(idx+4,1);
        if(off<12+count*8||!fits(off,8,total)||!fetch(r,at+off,sub,8,at+total))return FP_SIG_UNCERTAIN;
        uint32_t magic=word(sub,1),size=word(sub+4,1);
        if(size<8||!fits(off,size,total))return FP_SIG_UNCERTAIN;
        if(kind==0){
            if(cd||magic!=0xfade0c02||size<44)return FP_SIG_UNCERTAIN;
            cd=1;
        }
        if(kind==0x10000){
            if(magic!=0xfade0b01||cms)return FP_SIG_UNCERTAIN;
            cms=size>8?1:-1;
        }
    }
    if(!cd)return FP_SIG_UNCERTAIN;
    return cms>0?FP_SIG_CANDIDATE:FP_SIG_NOT_CANDIDATE;
}
static int thin(Reader *r,uint64_t base,uint64_t size,uint64_t end) {
    uint8_t h[32],cmd[16];
    if(!fits(base,size,end)||size<28||!fetch(r,base,h,28,end))return FP_SIG_UNCERTAIN;
    uint32_t magic=word(h,1);
    int be=(magic==0xfeedface||magic==0xfeedfacf);
    if(!be&&magic!=0xcefaedfe&&magic!=0xcffaedfe)return FP_SIG_UNCERTAIN;
    uint64_t hdr=(magic==0xfeedfacf||magic==0xcffaedfe)?32:28;
    uint32_t n=word(h+16,be),bytes=word(h+20,be);
    if(n>65535||n>bytes/8||!fits(hdr,bytes,size))return FP_SIG_UNCERTAIN;
    uint64_t pos=base+hdr,commandEnd=pos+bytes;
    int seen=0,outcome=FP_SIG_NOT_CANDIDATE;
    for(uint32_t i=0;i<n;i++){
        if(!fetch(r,pos,cmd,8,commandEnd))return FP_SIG_UNCERTAIN;
        uint32_t t=word(cmd,be),len=word(cmd+4,be);
        if(len<8||!fits(pos,len,commandEnd))return FP_SIG_UNCERTAIN;
        if(t==0x1d){
            if(seen||len!=16||!fetch(r,pos+8,cmd+8,8,commandEnd))return FP_SIG_UNCERTAIN;
            uint32_t off=word(cmd+8,be),sz=word(cmd+12,be);
            if(off<hdr+bytes||!fits(off,sz,size))return FP_SIG_UNCERTAIN;
            seen=1;outcome=signed_blob(r,base+off,base+off+sz);
            if(outcome==FP_SIG_UNCERTAIN)return outcome;
        }
        pos+=len;
    }
    return pos==commandEnd?outcome:FP_SIG_UNCERTAIN;
}
int fp_probe_signature(uint64_t end,FPReadWindow read_window,void *ctx) {
    Reader reader={.read=read_window,.ctx=ctx,.size=end,.budget=32};
    Reader *r=&reader;uint8_t h[8],a[32];
    if(!read_window||!fetch(r,0,h,8,end))return FP_SIG_UNCERTAIN;
    uint32_t m=word(h,1);
    if(m!=0xcafebabe&&m!=0xcafebabf&&m!=0xbebafeca&&m!=0xbfbafeca)return thin(r,0,end,end);
    int be=(m==0xcafebabe||m==0xcafebabf),w=(m==0xcafebabf||m==0xbfbafeca);
    uint32_t n=word(h+4,be),as=w?32:20;
    if(!n||n>64||!fits(8,(uint64_t)n*as,end))return FP_SIG_UNCERTAIN;
    int common=FP_SIG_UNCERTAIN;
    for(uint32_t i=0;i<n;i++){
        if(!fetch(r,8+(uint64_t)i*as,a,as,end))return FP_SIG_UNCERTAIN;
        uint64_t base=w?wide(a+8,be):word(a+8,be),size=w?wide(a+16,be):word(a+12,be);
        if(base<8+n*as)return FP_SIG_UNCERTAIN;
        int one=thin(r,base,size,end);
        if(one==FP_SIG_UNCERTAIN||(i&&common!=one))return FP_SIG_UNCERTAIN;
        common=one;
    }
    return common;
}
static int read_fd(void *ctx,uint64_t at,void *buffer,size_t len){
    uint8_t *p=buffer;
    while(len){
        ssize_t n=pread(*(int*)ctx,p,len,(off_t)at);
        if(n<0&&errno==EINTR)continue;
        if(n<=0)return n<0?errno:EIO;
        at+=(size_t)n;p+=n;len-=(size_t)n;
    }
    return 0;
}
int fp_embedded_signature_present(const char *path) {
    int fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0)return 0;
    struct stat st;
    int yes=!fstat(fd,&st)&&S_ISREG(st.st_mode)&&st.st_size>0&&
        fp_probe_signature((uint64_t)st.st_size,read_fd,&fd)==FP_SIG_CANDIDATE;
    close(fd);return yes;
}
