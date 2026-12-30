#ifndef __APPLE__
#define _FILE_OFFSET_BITS 64
#define _GNU_SOURCE
#endif
#include "ArchiveIdentityNative.h"
#include <fcntl.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/evp.h>
#endif
struct FAIFile { int fd; struct stat original; char *name; uint8_t originalSHA[32]; int hasSHA; };
static int same(const struct stat *a,const struct stat *b) {
    if(a->st_dev!=b->st_dev || a->st_ino!=b->st_ino || a->st_size!=b->st_size ||
       a->st_mode!=b->st_mode || !S_ISREG(b->st_mode)) return 0;
#ifdef __APPLE__
    return a->st_mtimespec.tv_sec==b->st_mtimespec.tv_sec && a->st_mtimespec.tv_nsec==b->st_mtimespec.tv_nsec &&
           a->st_ctimespec.tv_sec==b->st_ctimespec.tv_sec && a->st_ctimespec.tv_nsec==b->st_ctimespec.tv_nsec;
#else
    return a->st_mtim.tv_sec==b->st_mtim.tv_sec && a->st_mtim.tv_nsec==b->st_mtim.tv_nsec &&
           a->st_ctim.tv_sec==b->st_ctim.tv_sec && a->st_ctim.tv_nsec==b->st_ctim.tv_nsec;
#endif
}
int32_t FAIUnchanged(const FAIFile *p) {
    struct stat fd,name;
    return p && p->name && !fstat(p->fd,&fd) && !lstat(p->name,&name) &&
           same(&p->original,&fd) && same(&p->original,&name);
}
FAIFile *FAIOpen(const char *path) {
    if(!path) { errno=EINVAL; return NULL; }
    int fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK);
    if(fd<0) return NULL;
    FAIFile *p=calloc(1,sizeof(*p));
    if(!p){close(fd);errno=ENOMEM;return NULL;}
    p->fd=fd;
    int failure=0;
    if(fstat(fd,&p->original)) failure=errno;
    else if(!S_ISREG(p->original.st_mode)||p->original.st_size<0) failure=EINVAL;
    else if(!(p->name=strdup(path))) failure=ENOMEM;
    else if(!FAIUnchanged(p)) failure=ESTALE;
    if(failure){FAIClose(p);errno=failure;return NULL;}
    return p;
}
void FAIClose(FAIFile *p){if(p){close(p->fd);free(p->name);free(p);}}
int32_t FAIDescriptor(const FAIFile *p){return p?p->fd:-1;}
int32_t FAIFingerprint(FAIFile *p,uint8_t digest[32],uint64_t *byteCount,
                       uint32_t chunkBytes,FAIProgress cb,void *ctx){
    if(!p||!digest||!byteCount) return 1;
    p->hasSHA=0;
    if(!FAIUnchanged(p)) return 3;
    size_t chunk=chunkBytes < (64u<<10)?(64u<<10):chunkBytes>(1u<<20)?(1u<<20):chunkBytes;
    uint8_t *buf=malloc(chunk); if(!buf)return 1;
    uint64_t done=0,total=(uint64_t)p->original.st_size;
    int32_t result=0;
#ifdef __APPLE__
    CC_SHA256_CTX hash;
    if(CC_SHA256_Init(&hash)!=1)result=1;
#else
    EVP_MD_CTX *hash=EVP_MD_CTX_new();
    if(!hash||EVP_DigestInit_ex(hash,EVP_sha256(),NULL)!=1)result=1;
#endif
    while(!result){
        if(cb&&cb(ctx,done,total)){result=2;break;}
        if(done==total)break;
        size_t count=total-done<chunk?(size_t)(total-done):chunk;
        ssize_t n=pread(p->fd,buf,count,(off_t)done);
        if(n<0&&errno==EINTR)continue;
        if(n<=0){result=n?1:3;break;}
#ifdef __APPLE__
        if(CC_SHA256_Update(&hash,buf,(CC_LONG)n)!=1){result=1;break;}
#else
        if(EVP_DigestUpdate(hash,buf,(size_t)n)!=1){result=1;break;}
#endif
        done+=(uint64_t)n;
    }
    if(!result&&!FAIUnchanged(p))result=3;
    if(!result){
#ifdef __APPLE__
        if(CC_SHA256_Final(digest,&hash)!=1)result=1;
#else
        unsigned count=0;
        if(EVP_DigestFinal_ex(hash,digest,&count)!=1||count!=32)result=1;
#endif
    }
#ifndef __APPLE__
    EVP_MD_CTX_free(hash);
#endif
    if(!result){memcpy(p->originalSHA,digest,32);p->hasSHA=1;*byteCount=done;}
    free(buf);return result;
}
int32_t FAIRecordedOriginal(const FAIFile *p,uint8_t out[32],uint64_t *bytes){
    if(!p||!out||!bytes||!p->hasSHA||!FAIUnchanged(p))return 0;
    memcpy(out,p->originalSHA,32);*bytes=(uint64_t)p->original.st_size;return 1;
}
int32_t FAIDigestBytes(const void *src,uint32_t length,uint8_t digest[32]){
    if(!src||!length||!digest)return 1;
#ifdef __APPLE__
    return CC_SHA256(src,length,digest)?0:1;
#else
    unsigned n=0;return EVP_Digest(src,length,digest,&n,EVP_sha256(),NULL)==1&&n==32?0:1;
#endif
}
int32_t FAITryLock(const char *path){
    if(!path)return -1;
    int fd=open(path,O_RDWR|O_NOFOLLOW|O_CREAT|O_CLOEXEC,0600);
    if(fd<0)return -1;
    struct stat s;
    if(fstat(fd,&s)||!S_ISREG(s.st_mode)||s.st_nlink!=1){close(fd);return -1;}
    if(!flock(fd,LOCK_EX|LOCK_NB))return fd;
    int e=errno;close(fd);return e==EWOULDBLOCK||e==EAGAIN?-2:-1;
}
void FAIUnlock(int32_t fd){if(fd>=0)close(fd);}
