// Canonical, seekable, read-only STORE ZIP. No file creation, writes, mappings,
// hardlinks, or whole-archive buffers. Member names/modes come exclusively from
// the admitted FEAppTree. ZIP64 sentinels/extras are emitted only when required.
#ifndef __APPLE__
#define _DEFAULT_SOURCE
#define _FILE_OFFSET_BITS 64
#define _POSIX_C_SOURCE 200809L
#endif
#include "VirtualStore.h"
#include <sys/stat.h>
#include <unistd.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <stdatomic.h>
#include <strings.h>
#include <zlib.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#endif

enum { BLOCK=256*1024, DIGEST=32, INDEX_LIMIT=32*1024*1024, READ_LIMIT=1024*1024, NAME_LIMIT=4095 };
// Header fixed parts including ZIP64 extra fields are < 80 bytes; names are
// copied from the separately bounded pinned tree only when that header is read.
typedef struct {
    uint64_t local, central, size;
    uint32_t hashBase, crc, mode;
    uint16_t nameLen, localLen, centralLen;
    int isDir;
} Member;
struct FEVirtualZip {
    const FEAppTree *tree;
    Member *members;
    unsigned char *hash, *block;
    uint64_t count, central, end, size, indexBytes;
    uint32_t cached;
    unsigned char footer[98];
    pthread_mutex_t mutex;
    atomic_bool cancel;
    int failed;
};
static int sha(const unsigned char *p,size_t n,unsigned char out[DIGEST]){
#ifdef __APPLE__
    return CC_SHA256(p,(CC_LONG)n,out)==out?0:EIO;
#else
    return SHA256(p,n,out)==out?0:EIO;
#endif
}
static void put16(unsigned char **p,uint16_t v){
    *(*p)++=(unsigned char)v;*(*p)++=(unsigned char)(v>>8);
}
static void put32(unsigned char **p,uint32_t v){put16(p,(uint16_t)v);put16(p,(uint16_t)(v>>16));}
static void put64(unsigned char **p,uint64_t v){put32(p,(uint32_t)v);put32(p,(uint32_t)(v>>32));}
static int advance(uint64_t *v,uint64_t n){
    if(n>(uint64_t)INT64_MAX-*v)return EOVERFLOW;
    *v+=n;return 0;
}
static int read_at(int fd,uint64_t off,unsigned char *dst,size_t n){
    while(n){
        ssize_t got=pread(fd,dst,n,(off_t)off);
        if(got<0&&errno==EINTR)continue;
        if(got<=0)return got<0?errno:EIO;
        off+=(size_t)got;dst+=got;n-=(size_t)got;
    }
    return 0;
}
// Both sizes have sentinel values together for STORE; include the local offset
// only if that classic central-directory field is also a sentinel (APPNOTE 4.5.3).
static unsigned extra_len(int sizes,int offset){
    return sizes||offset?4u+16u*sizes+8u*offset:0;
}
static size_t header(const FEVirtualZip *z,uint64_t i,int central,unsigned char *out){
    const Member *m=&z->members[i];
    const char *app=fe_app_tree_name(z->tree), *path=fe_app_tree_path(z->tree,i);
    unsigned char *p=out;
    int sizes=m->size>=UINT32_MAX, offset=central&&m->local>=UINT32_MAX;
    uint32_t size=sizes?UINT32_MAX:(uint32_t)m->size;
    unsigned extra=extra_len(sizes,offset);
    put32(&p,central?0x02014b50:0x04034b50);
    if(central)put16(&p,(3u<<8)|45u); // Unix creator, external POSIX mode
    put16(&p,(sizes||m->local>=UINT32_MAX)?45u:20u);put16(&p,1u<<11);put16(&p,0);
    put16(&p,0);put16(&p,33); // 1980-01-01; no private source times
    put32(&p,m->crc);put32(&p,size);put32(&p,size);
    put16(&p,m->nameLen);put16(&p,(uint16_t)extra);
    if(central){
        put16(&p,0);put16(&p,0);put16(&p,0);
        put32(&p,((m->mode&(S_IFMT|0777))<<16)|(m->isDir?0x10u:0));
        put32(&p,offset?UINT32_MAX:(uint32_t)m->local);
    }
    memcpy(p,"Payload/",8);p+=8;
    size_t n=strlen(app);memcpy(p,app,n);p+=n;
    if(*path){*p++='/';n=strlen(path);memcpy(p,path,n);p+=n;}
    if(m->isDir)*p++='/';
    if(extra){
        put16(&p,1);put16(&p,(uint16_t)(extra-4));
        if(sizes){put64(&p,m->size);put64(&p,m->size);}
        if(offset)put64(&p,m->local);
    }
    return (size_t)(p-out);
}
static int build_footer(FEVirtualZip *z){
    uint64_t cdSize=z->end-z->central;
    unsigned char *p=z->footer;
    if(z->central>=UINT32_MAX||cdSize>=UINT32_MAX||z->count>=UINT16_MAX){
        put32(&p,0x06064b50);put64(&p,44);put16(&p,(3u<<8)|45u);put16(&p,45);
        put32(&p,0);put32(&p,0);put64(&p,z->count);put64(&p,z->count);
        put64(&p,cdSize);put64(&p,z->central);
        put32(&p,0x07064b50);put32(&p,0);put64(&p,z->end);put32(&p,1);
    }
    put32(&p,0x06054b50);put16(&p,0);put16(&p,0);
    uint16_t count=z->count>=UINT16_MAX?UINT16_MAX:(uint16_t)z->count;
    put16(&p,count);put16(&p,count);
    put32(&p,cdSize>=UINT32_MAX?UINT32_MAX:(uint32_t)cdSize);
    put32(&p,z->central>=UINT32_MAX?UINT32_MAX:(uint32_t)z->central);put16(&p,0);
    z->size=z->end;return advance(&z->size,(size_t)(p-z->footer));
}
void fe_vzip_close(FEVirtualZip *z){
    if(!z)return;
    pthread_mutex_destroy(&z->mutex);free(z->block);free(z->hash);free(z->members);free(z);
}
int fe_vzip_create_staged(const FEAppTree *t,const FEAppTree *original,fe_app_cancel_cb stop,fe_app_progress_cb progress,
                   void *ctx,FEVirtualZip **out){
    if(!out)return EINVAL;
    *out=NULL;
    if(!t)return EINVAL;
    const char *app=fe_app_tree_name(t);
    size_t appLen=strlen(app);
    if(appLen<=4||strcasecmp(app+appLen-4,".app"))return EINVAL;
    int e=fe_app_tree_validate_portable_metadata(t,stop,ctx);if(e)return e;
    uint64_t count=fe_app_tree_count(t),total=fe_app_tree_bytes(t);
    if(!count||count>(INDEX_LIMIT-BLOCK-sizeof(FEVirtualZip))/sizeof(Member))return EFBIG;
    FEVirtualZip *z=calloc(1,sizeof(*z));if(!z)return ENOMEM;
    if((e=pthread_mutex_init(&z->mutex,NULL))){free(z);return e;}
    atomic_init(&z->cancel,0);z->tree=t;z->count=count;z->cached=UINT32_MAX;
    z->indexBytes=sizeof(*z)+count*sizeof(Member)+BLOCK;
    z->members=calloc((size_t)count,sizeof(Member));if(!z->members){e=ENOMEM;goto fail;}
    uint64_t hashes=0,at=0;
    for(uint64_t i=0;i<count;i++){
        if(stop&&stop(ctx)){e=ECANCELED;goto fail;}
        Member *m=&z->members[i];
        const char *p=fe_app_tree_path(t,i);
        uint32_t mode=fe_app_tree_mode(t,i);m->mode=fe_app_tree_output_mode(t,i,original);
        m->isDir=S_ISDIR(mode);if(!m->isDir&&!S_ISREG(mode)){e=ENOTSUP;goto fail;}
        size_t nameLen=8+appLen+(*p?1+strlen(p):0)+(size_t)m->isDir;
        if(nameLen>NAME_LIMIT){e=ENAMETOOLONG;goto fail;}
        m->nameLen=(uint16_t)nameLen;m->local=at;m->size=fe_app_tree_size(t,i);
        int large=m->size>=UINT32_MAX;
        m->localLen=(uint16_t)(30+nameLen+extra_len(large,0));
        m->centralLen=(uint16_t)(46+nameLen+extra_len(large,at>=UINT32_MAX));
        if((e=advance(&at,m->localLen))||(e=advance(&at,m->size)))goto fail;
        m->hashBase=(uint32_t)hashes; hashes+=m->size/BLOCK+(m->size%BLOCK!=0);
        if(hashes>(INDEX_LIMIT-z->indexBytes)/DIGEST){e=EFBIG;goto fail;}
    }
    z->indexBytes+=hashes*DIGEST;z->central=at;
    for(uint64_t i=0;i<count;i++){
        z->members[i].central=at;if((e=advance(&at,z->members[i].centralLen)))goto fail;
    }
    z->end=at;if((e=build_footer(z)))goto fail;
    z->hash=malloc(hashes?(size_t)hashes*DIGEST:1);z->block=malloc(BLOCK);
    if(!z->hash||!z->block){e=ENOMEM;goto fail;}
    uint64_t done=0;if(progress)progress(ctx,0,(int64_t)total);
    for(uint64_t i=0;i<count;i++){
        if(stop&&stop(ctx)){e=ECANCELED;goto fail;}
        Member *m=&z->members[i];if(m->isDir)continue;
        int fd;if((e=fe_app_tree_open_file(t,i,&fd)))goto fail;
        uLong crc=crc32(0L,Z_NULL,0);
        for(uint64_t off=0;off<m->size;){
            if(stop&&stop(ctx)){e=ECANCELED;break;}
            uint32_t n=m->size-off<BLOCK?(uint32_t)(m->size-off):BLOCK;
            if((e=read_at(fd,off,z->block,n)))break;
            crc=crc32(crc,z->block,n);
            if((e=sha(z->block,n,z->hash+(m->hashBase+off/BLOCK)*DIGEST)))break;
            done+=n;off+=n;if(progress)progress(ctx,(int64_t)done,(int64_t)total);
        }
        if(!e)e=fe_app_tree_check_file(t,i,fd);
        close(fd);if(e)goto fail;m->crc=(uint32_t)crc;
    }
    if(done!=total){e=ESTALE;goto fail;}
    if((e=fe_app_tree_validate_portable_metadata(t,stop,ctx)))goto fail;
    *out=z;return 0;
fail:fe_vzip_close(z);return e;
}
int fe_vzip_create(const FEAppTree *t,fe_app_cancel_cb stop,fe_app_progress_cb progress,void *ctx,FEVirtualZip **out){
    return fe_vzip_create_staged(t,NULL,stop,progress,ctx,out);
}
uint64_t fe_vzip_size(const FEVirtualZip *z){return z?z->size:0;}
uint64_t fe_vzip_index_bytes(const FEVirtualZip *z){return z?z->indexBytes:0;}
static int stopped(void *ctx){return atomic_load(&((FEVirtualZip*)ctx)->cancel);}
void fe_vzip_cancel(FEVirtualZip *z){if(z)atomic_store(&z->cancel,1);}
int fe_vzip_validate(FEVirtualZip *z){
    if(!z)return EINVAL;
    pthread_mutex_lock(&z->mutex);
    int e=z->failed;
    if(!e)e=fe_app_tree_validate(z->tree,stopped,z);
    if(e)z->failed=e;
    pthread_mutex_unlock(&z->mutex);return e;
}
static uint64_t locate(const FEVirtualZip *z,uint64_t off,int central){
    uint64_t lo=0,hi=z->count;
    while(lo+1<hi){
        uint64_t mid=lo+(hi-lo)/2;
        uint64_t at=central?z->members[mid].central:z->members[mid].local;
        if(at<=off)lo=mid;else hi=mid;
    }
    return lo;
}
static int member_bytes(FEVirtualZip *z,uint64_t i,uint64_t off,unsigned char *dst,size_t n){
    const Member *m=&z->members[i];
    int fd,e=fe_app_tree_open_file(z->tree,i,&fd);if(e)return e;
    while(n){
        if(stopped(z)){e=ECANCELED;break;}
        uint64_t base=off-off%BLOCK, id=m->hashBase+base/BLOCK;
        size_t length=m->size-base<BLOCK?(size_t)(m->size-base):BLOCK;
        if(id!=z->cached){
            unsigned char digest[DIGEST];
            if((e=read_at(fd,base,z->block,length)))break;
            if((e=sha(z->block,length,digest)))break;
            if(memcmp(digest,z->hash+id*DIGEST,DIGEST)){e=ESTALE;break;}
            z->cached=(uint32_t)id;
        }
        size_t part=length-(size_t)(off-base);if(n<part)part=n;
        memcpy(dst,z->block+(size_t)(off-base),part);off+=part;n-=part;dst+=part;
    }
    if(!e)e=fe_app_tree_check_file(z->tree,i,fd);
    close(fd);return e;
}
int fe_vzip_read(FEVirtualZip *z,uint64_t off,void *out,size_t count){
    if(!z||(!out&&count)||count>READ_LIMIT||off>z->size||count>z->size-off)return EINVAL;
    unsigned char *dst=out,buf[NAME_LIMIT+80];
    size_t left=count;
    pthread_mutex_lock(&z->mutex);
    int e=z->failed;
    if(!e)e=fe_app_tree_check_selection(z->tree);
    while(!e&&left){
        if(stopped(z)){e=ECANCELED;break;}
        size_t n;
        if(off>=z->end){
            n=(size_t)(z->size-off);if(left<n)n=left;memcpy(dst,z->footer+(off-z->end),n);
        }else{
            int central=off>=z->central;uint64_t i=locate(z,off,central);
            const Member *m=&z->members[i];uint64_t rel=off-(central?m->central:m->local);
            size_t len=central?m->centralLen:m->localLen;
            if(rel<len){
                if(header(z,i,central,buf)!=len){e=EIO;break;}
                n=len-(size_t)rel;if(left<n)n=left;memcpy(dst,buf+(size_t)rel,n);
            }else{
                if(central||rel-len>=m->size){e=EIO;break;}
                uint64_t available=m->size-(rel-len);
                n=available<left?(size_t)available:left;
                e=member_bytes(z,i,rel-len,dst,n);
            }
        }
        left-=n;off+=n;dst+=n;
    }
    if(!e)e=stopped(z)?ECANCELED:fe_app_tree_check_selection(z->tree);
    if(e){z->failed=e;if(count)memset(out,0,count);}
    pthread_mutex_unlock(&z->mutex);return e;
}
