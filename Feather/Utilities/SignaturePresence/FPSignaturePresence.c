/* Identify provisioned-signature candidates without loading or modifying code.
 * This is deliberately NOT a signature, trust, device or revocation validator.
 * Apple remains the installation authority. All reads are bounded. */
#define _POSIX_C_SOURCE 200809L
#include "FPSignaturePresence.h"
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <errno.h>

static uint32_t word(const uint8_t *p,int be) {
    return be ? ((uint32_t)p[0]<<24 | (uint32_t)p[1]<<16 | (uint32_t)p[2]<<8 | p[3])
              : ((uint32_t)p[3]<<24 | (uint32_t)p[2]<<16 | (uint32_t)p[1]<<8 | p[0]);
}
static uint64_t wide(const uint8_t *p,int be) {
    return ((uint64_t)word(p+(be?0:4),be)<<32) | word(p+(be?4:0),be);
}
static int fits(uint64_t at,uint64_t n,uint64_t end) { return at<=end && n<=end-at; }
static int fetch(int fd,uint64_t at,void *ptr,size_t len,uint64_t end) {
    if (!fits(at,len,end) || at>INT64_MAX) return 0;
    uint8_t *p=ptr;
    while (len) {
        ssize_t n=pread(fd,p,len,(off_t)at);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) return 0;
        at+=(size_t)n; p+=n; len-=(size_t)n;
    }
    return 1;
}
static int signed_blob(int fd,uint64_t at,uint64_t limit) {
    uint8_t h[12],idx[8],sub[8];
    if (!fetch(fd,at,h,sizeof h,limit) || word(h,1)!=0xfade0cc0) return 0;
    uint32_t total=word(h+4,1), count=word(h+8,1);
    if (!fits(at,total,limit) || total<12 || count==0 || count>1024 || count>(total-12)/8) return 0;
    int cd=0,cms=0;
    for (uint32_t i=0;i<count;i++) {
        if (!fetch(fd,at+12+8ULL*i,idx,8,at+total)) return 0;
        uint32_t kind=word(idx,1), off=word(idx+4,1);
        if(off<12+count*8 || !fits(off,8,total) || !fetch(fd,at+off,sub,8,at+total)) return 0;
        uint32_t magic=word(sub,1),size=word(sub+4,1);
        if(size<8 || !fits(off,size,total)) return 0;
        if(kind==0 && magic==0xfade0c02 && size>=44) cd=1;
        if(kind==0x10000 && magic==0xfade0b01 && size>8) cms=1;
    }
    return cd && cms;
}
static int thin(int fd,uint64_t base,uint64_t size,uint64_t end) {
    uint8_t h[32],cmd[16];
    if(!fits(base,size,end)||size<28||!fetch(fd,base,h,28,end))return 0;
    uint32_t magic=word(h,1);
    int be=(magic==0xfeedface||magic==0xfeedfacf);
    if(!be && magic!=0xcefaedfe && magic!=0xcffaedfe)return 0;
    uint64_t hdr=(magic==0xfeedfacf||magic==0xcffaedfe)?32:28;
    uint32_t n=word(h+16,be), bytes=word(h+20,be);
    if(n>65535||n>bytes/8||!fits(hdr,bytes,size))return 0;
    uint64_t pos=base+hdr, commandEnd=pos+bytes;
    int present=0;
    for(uint32_t i=0;i<n;i++) {
        if(!fetch(fd,pos,cmd,8,commandEnd))return 0;
        uint32_t t=word(cmd,be), len=word(cmd+4,be);
        if(len<8 || !fits(pos,len,commandEnd))return 0;
        if(t==0x1d) {
            if(present || len!=16 || !fetch(fd,pos+8,cmd+8,8,commandEnd))return 0;
            uint32_t off=word(cmd+8,be),sz=word(cmd+12,be);
            if(off<hdr+bytes || !fits(off,sz,size) || !signed_blob(fd,base+off,base+off+sz))return 0;
            present=1;
        }
        pos+=len;
    }
    return present && pos==commandEnd;
}
int fp_embedded_signature_present(const char *path) {
    int fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
    if(fd<0)return 0;
    struct stat st; uint8_t h[8],a[32]; int yes=0;
    if(fstat(fd,&st)||!S_ISREG(st.st_mode)||st.st_size<8)goto done;
    uint64_t end=(uint64_t)st.st_size;
    if(!fetch(fd,0,h,8,end))goto done;
    uint32_t m=word(h,1);
    if(m!=0xcafebabe && m!=0xcafebabf && m!=0xbebafeca && m!=0xbfbafeca){yes=thin(fd,0,end,end);goto done;}
    int be=(m==0xcafebabe||m==0xcafebabf),w=(m==0xcafebabf||m==0xbfbafeca);
    uint32_t n=word(h+4,be),as=w?32:20;
    if(!n||n>64||!fits(8,(uint64_t)n*as,end))goto done;
    for(uint32_t i=0;i<n;i++){
        if(!fetch(fd,8+(uint64_t)i*as,a,as,end))goto done;
        uint64_t base=w?wide(a+8,be):word(a+8,be),size=w?wide(a+16,be):word(a+12,be);
        if(base<8+n*as || !thin(fd,base,size,end))goto done;
    }
    yes=1;
done:
    close(fd);return yes;
}
