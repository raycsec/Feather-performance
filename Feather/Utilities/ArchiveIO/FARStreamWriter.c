/* Archive the verified member stream directly into one private provisional
   file; no app tree, whole-file buffer, per-entry file or second IPA copy.
   MiniZip is the same version/ABI already linked by the project (Zip 2.1.2). */
#ifndef __APPLE__
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#endif
#include "FARStreamWriter.h"
#include "FARCodecLeaseImpl.h"
#include "FARCompressionPolicy.h"
#include "FARDeflatePool.h"
#include "../../Backend/Snapshots/FeatherSnapshot.h"
#include "../../../ThirdPartyNotices/ArchiveIOMiniZip/zip.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#ifdef __APPLE__
#include <sys/param.h>
#include <sys/mount.h>
#else
#include <sys/statvfs.h>
#endif
#include <time.h>
#include <unistd.h>

#define SZIP_PATH 4096
#define SZIP_CENTRAL_MAX (64u << 20)
#define SZIP_IO_STEP (1u << 20)
struct Stream {
    int dir, fd, err, level, regular, infoSeen;
    uint64_t reserve, untilSpaceCheck, central, remaining;
    char root[256];
    /* Only adaptive members need to delay their header until the first
       verified chunk arrives. No data buffer, sniff pass or rewind. */
    char member[SZIP_PATH];
    zip_fileinfo meta;
    unsigned char extra[9];
    unsigned extraLen;
    int awaitingPrefix, raw;
    unsigned workers;
    struct FARLease *lease;
    uint64_t pollBytes, nextPoll;
    FDPool *pool;
    zipFile zip;
    int (*stop)(void *);
    void (*notify)(void *,int64_t,int64_t);
    void *user;
};
static int stopped(void *p) {
    struct Stream *s=p;
    return s->stop && s->stop(s->user);
}
static void notify(void *p,int64_t done,int64_t total) {
    struct Stream *s=p;
    if(s->notify)s->notify(s->user,done,total);
}
static int room(struct Stream *s,uint64_t need) {
#ifdef __APPLE__
    struct statfs v;
    if(fstatfs(s->fd,&v))return errno;
    uint64_t count=v.f_bavail, unit=v.f_bsize;
#else
    struct statvfs v;
    if(fstatvfs(s->fd,&v))return errno;
    uint64_t count=v.f_bavail, unit=v.f_frsize;
#endif
    if(!unit)return EIO;
    uint64_t free=count>UINT64_MAX/unit?UINT64_MAX:count*unit;
    if(free<s->reserve || free-s->reserve<need)return ENOSPC;
    s->untilSpaceCheck=free-s->reserve;
    if(s->untilSpaceCheck>SZIP_IO_STEP)s->untilSpaceCheck=SZIP_IO_STEP;
    return 0;
}

/* Buffered stdio is essential: MiniZip writes small header fields as well as
   data blocks. The library never reopens a user-controlled pathname. */
static voidpf ZCALLBACK io_open(voidpf ctx,const void *unused,int mode) {
    (void)unused; (void)mode;
    struct Stream *s=ctx;
    int fd=dup(s->fd);
    if(fd<0){s->err=errno;return NULL;}
    FILE *f=fdopen(fd,"r+b");
    if(!f){s->err=errno;close(fd);}
    return f;
}
static uLong ZCALLBACK io_read(voidpf ctx,voidpf file,void *data,uLong n) {
    (void)ctx;return (uLong)fread(data,1,n,file);
}
static uLong ZCALLBACK io_write(voidpf ctx,voidpf file,const void *data,uLong n) {
    struct Stream *s=ctx;
    if(s->err)return 0;
    if(n>s->untilSpaceCheck){
        if(stopped(s)){s->err=ECANCELED;return 0;}
        if((s->err=room(s,n))!=0)return 0;
    }
    s->untilSpaceCheck=n>=s->untilSpaceCheck?0:s->untilSpaceCheck-n;
    size_t actual=fwrite(data,1,n,file);
    if(actual<n)s->err=errno?errno:EIO;
    return (uLong)actual;
}
static ZPOS64_T ZCALLBACK io_tell(voidpf ctx,voidpf f) {
    off_t pos=ftello(f);if(pos<0)((struct Stream*)ctx)->err=errno;return (ZPOS64_T)pos;
}
static long ZCALLBACK io_seek(voidpf ctx,voidpf f,ZPOS64_T pos,int origin) {
    int whence=origin==ZLIB_FILEFUNC_SEEK_SET?SEEK_SET:origin==ZLIB_FILEFUNC_SEEK_CUR?SEEK_CUR:SEEK_END;
    if(pos>INT64_MAX){((struct Stream*)ctx)->err=EOVERFLOW;return -1;}
    if(fseeko(f,(off_t)pos,whence)){((struct Stream*)ctx)->err=errno;return -1;}return 0;
}
static int ZCALLBACK io_close(voidpf ctx,voidpf f) {
    if(fclose(f)){((struct Stream*)ctx)->err=errno?errno:EIO;return -1;}return 0;
}
static int ZCALLBACK io_error(voidpf ctx,voidpf f) { return ((struct Stream*)ctx)->err||ferror(f); }

static int valid_component(const char *p,size_t n) {
    if(!n||n>255||(n==1&&p[0]=='.')||(n==2&&!memcmp(p,"..",2)))return 0;
    for(size_t i=0;i<n;i++)if((unsigned char)p[i]<32||p[i]=='\\'||p[i]==':')return 0;
    return 1;
}
/* Deliberately keep the same conservative symlink profile as the IPA reader:
   relative components within this directory, no ".."/absolute/path tricks. */
static int valid_path(const char *p) {
    if(!p||!*p||strnlen(p,SZIP_PATH)>=SZIP_PATH)return 0;
    unsigned depth=0;
    for(;;){const char *slash=strchr(p,'/');size_t n=slash?(size_t)(slash-p):strlen(p);
        if(!valid_component(p,n)||++depth>128)return 0;
        if(!slash)return 1;
        p=slash+1;
    }
}

static int zip_error(struct Stream *s) { return s->err?s->err:EIO; }
static int open_member(struct Stream *s,int level,uint64_t size) {
    int large=size>=UINT32_MAX || (level!=0 && size>=UINT32_MAX-(8u<<20));
    return zipOpenNewFileInZip4_64(s->zip,s->member,&s->meta,s->extra,s->extraLen,s->extra,s->extraLen,NULL,
        level?Z_DEFLATED:0,level,s->raw,-MAX_WBITS,DEF_MEM_LEVEL,Z_DEFAULT_STRATEGY,NULL,0,(3u<<8)|45,1u<<11,large)
        ==ZIP_OK?0:zip_error(s);
}
static int raw_bytes(void *ctx,const unsigned char *data,size_t n);
/* Poll only at sink boundaries, never inside MiniZip or a codec thread.
   In a long member the store delivers bounded verified chunks; both time
   and byte quanta bound how long a progressing writer overlooks a waiter.
   Explicit-width clients do no polling. Width never grows mid-operation. */
static int adjust_width(struct Stream *s,size_t incoming) {
    if (!s->lease || s->workers<=1) return 0;
    struct timespec t;
    uint64_t now=0;
    if (clock_gettime(CLOCK_MONOTONIC,&t)==0)
        now=(uint64_t)t.tv_sec*UINT64_C(1000000000)+(uint64_t)t.tv_nsec;
    s->pollBytes+=incoming;
    if (now && now<s->nextPoll && s->pollBytes<(4u<<20)) return 0;
    s->nextPoll=now+250000000;s->pollBytes=0;
    unsigned keep=s->lease->target(s->lease);
    if (!keep || keep>=s->workers) return 0;
    if (s->pool && s->pool->count>keep) {
        if (s->raw) {
            int err=fdp_shrink(s->pool,keep,raw_bytes,s);
            if (err) return err;
        } else {
            /* Previous member finished: no partially emitted ZIP payload. */
            fdp_retire_suffix(s->pool,keep==1?0:keep);
        }
    }
    s->workers=keep;
    s->lease->retire(s->lease,keep);
    return 0;
}
static int begin(void *ctx,const char *path,int type,uint32_t mode,int64_t stamp,uint64_t size,const char *target) {
    struct Stream *s=ctx;
    if(stopped(s))return ECANCELED;
    if(s->regular||!valid_path(path))return EBADMSG;
    int adjust=adjust_width(s,0);if(adjust)return adjust;
    const char *slash=strchr(path,'/');
    size_t rootlen=slash?(size_t)(slash-path):strlen(path);
    if(!*s->root){
        if(type!='D'||slash||rootlen<=4||strcasecmp(path+rootlen-4,".app"))return EBADMSG;
        memcpy(s->root,path,rootlen+1);
    }else if(!slash||strlen(s->root)!=rootlen||memcmp(s->root,path,rootlen))return EBADMSG;
    if(type!='F'&&type!='D'&&type!='L')return EINVAL;
    /* IPA transfer is not a special-permission installer. Do not silently
       change metadata, and never publish privileged modes to a ZIP client. */
    if(mode & ~0777u)return ENOTSUP;
    if(type=='L'&&(!valid_path(target)||strlen(target)!=size))return EBADMSG;
    if(type=='D'&&size)return EBADMSG;
    int len=snprintf(s->member,sizeof(s->member),"Payload/%s%s",path,type=='D'?"/":"");
    if(len<=0||(size_t)len>=sizeof(s->member))return ENAMETOOLONG;
    s->central+=(uint64_t)len+256;
    if(s->central>SZIP_CENTRAL_MAX)return EFBIG;
    if(slash&&type=='F'&&!strcmp(slash,"/Info.plist"))s->infoSeen=1;
    zip_fileinfo meta={0};
    uint32_t ft=type=='D'?S_IFDIR:type=='L'?S_IFLNK:S_IFREG;
    meta.external_fa=((uLong)(ft|(mode&0777))<<16)|(type=='D'?0x10:0);
    /* DOS timestamp has coarse precision and a limited epoch. Also encode
       the standard UT extra record when the saved second fits its field. */
    time_t t=(time_t)stamp;
    struct tm utc;
    if((int64_t)t!=stamp||!gmtime_r(&t,&utc)||utc.tm_year<80||utc.tm_year>207){
        meta.dosDate=(1u<<21)|(1u<<16);
    }else{
        meta.dosDate=((uint32_t)(utc.tm_year-80)<<25)|((uint32_t)(utc.tm_mon+1)<<21)|
            ((uint32_t)utc.tm_mday<<16)|((uint32_t)utc.tm_hour<<11)|((uint32_t)utc.tm_min<<5)|(uint32_t)(utc.tm_sec/2);
    }
    unsigned char ut[]={0x55,0x54,5,0,1,(unsigned char)stamp,(unsigned char)((uint64_t)stamp>>8),
        (unsigned char)((uint64_t)stamp>>16),(unsigned char)((uint64_t)stamp>>24)};
    s->meta=meta;memcpy(s->extra,ut,sizeof(ut));
    s->extraLen=(stamp>=0&&stamp<=INT32_MAX)?sizeof(ut):0;
    if(type=='F'){
        s->remaining=size;
        s->regular=1;
        s->awaitingPrefix=(s->level==-2 && size>0);
        if(s->awaitingPrefix)return 0;
    }
    int level=type!='F'||s->level==-2?0:s->level;
    int rc=open_member(s,level,size);if(rc||type=='F')return rc;
    if(type=='L'&&zipWriteInFileInZip(s->zip,target,(unsigned)size)!=ZIP_OK)return zip_error(s);
    return zipCloseFileInZip(s->zip)==ZIP_OK?0:zip_error(s);
}
static int raw_bytes(void *ctx,const unsigned char *data,size_t n) {
    struct Stream *s=ctx;
    if(stopped(s))return ECANCELED;
    return zipWriteInFileInZip(s->zip,data,(unsigned)n)==ZIP_OK?0:zip_error(s);
}
static int bytes(void *ctx,const void *data,size_t count) {
    struct Stream *s=ctx;
    if(!s->regular||count>s->remaining)return EBADMSG;
    int adjust=adjust_width(s,count);if(adjust)return adjust;
    const unsigned char *p=data;
    if(count&&s->awaitingPrefix){
        if(stopped(s))return ECANCELED;
        int level=far_adaptive_level(p,count<64?count:64);
        if(level==1 && s->workers>1 && s->remaining>=2u*FDP_BLOCK){
            if(!s->pool)s->pool=calloc(1,sizeof(*s->pool));
            if(s->pool)s->raw=fdp_open(s->pool,s->workers);
        }
        int rc=open_member(s,level,s->remaining);if(rc)return rc;
        s->awaitingPrefix=0;
    }
    if(s->raw){
        int e=fdp_feed(s->pool,p,count,raw_bytes,s);if(e)return e;
        s->remaining-=count;return 0;
    }
    while(count){
        if(stopped(s))return ECANCELED;
        unsigned k=count>65536?65536:(unsigned)count;
        if(zipWriteInFileInZip(s->zip,p,k)!=ZIP_OK)return zip_error(s);
        p+=k;count-=k;s->remaining-=k;
    }
    return 0;
}
static int end(void *ctx) {
    struct Stream *s=ctx;
    if(!s->regular||s->remaining)return EBADMSG;
    s->regular=0;
    if(s->raw){
        int e=fdp_finish(s->pool,raw_bytes,s);s->raw=0;
        if(e)return e;
        int rc=zipCloseFileInZipRaw64(s->zip,s->pool->size,s->pool->crc)==ZIP_OK?0:zip_error(s);
        if (s->workers==1) {fdp_destroy(s->pool);free(s->pool);s->pool=NULL;}
        return rc;
    }
    return zipCloseFileInZip(s->zip)==ZIP_OK?0:zip_error(s);
}
static int outside_store(int d,const char *store) {
    struct stat st,here,up;
    if(lstat(store,&st)||!S_ISDIR(st.st_mode))return 0;
    int cur=dup(d);if(cur<0)return 0;
    int ok=0;
    for(unsigned depth=0;depth<256;depth++){
        if(fstat(cur,&here)||(here.st_dev==st.st_dev&&here.st_ino==st.st_ino))break;
        int next=openat(cur,"..",O_RDONLY|O_CLOEXEC|O_DIRECTORY);
        if(next<0)break;
        close(cur);cur=next;
        if(fstat(cur,&up))break;
        if(here.st_dev==up.st_dev&&here.st_ino==up.st_ino){ok=1;break;}
    }
    close(cur);return ok;
}
static int write_snapshot(const char *store,const char *uuid,const char *generation,const char *dest,int compression,uint64_t reserve,unsigned workers,struct FARLease *lease,
                        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *context) {
    if(!store||!uuid||!dest||compression< -2||compression>9||strlen(dest)>=SZIP_PATH)return EINVAL;
    const char *slash=strrchr(dest,'/');
    if(!slash||slash==dest||!valid_component(slash+1,strlen(slash+1)))return EINVAL;
    char parent[SZIP_PATH];
    size_t plen=(size_t)(slash-dest);memcpy(parent,dest,plen);parent[plen]=0;
    struct Stream s={.dir=-1,.fd=-1,.level=compression,.reserve=reserve,.workers=workers,.lease=lease,.stop=cancelled,.notify=progress,.user=context};
    if(stopped(&s))return ECANCELED;
    s.dir=open(parent,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if(s.dir<0)return errno;
    int err=0,created=0;
    char part[]=".snapshot-ipa-0000000000000000";
    if(!outside_store(s.dir,store)){err=EINVAL;goto done;}
    struct stat st;
    if(fstatat(s.dir,slash+1,&st,AT_SYMLINK_NOFOLLOW)==0){err=EEXIST;goto done;}
    if(errno!=ENOENT){err=errno;goto done;}
    /* UUID has no bearing on the path we write. Create exclusively relative
       to the pinned directory; do not follow or truncate an existing entry. */
    for(unsigned i=0;i<32;i++){
        uint64_t random;arc4random_buf(&random,sizeof(random));
        snprintf(part,sizeof(part),".snapshot-ipa-%016llx",(unsigned long long)random);
        s.fd=openat(s.dir,part,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
        if(s.fd>=0){created=1;break;}
        if(errno!=EEXIST)break;
    }
    if(s.fd<0){err=errno;goto done;}
    if((err=room(&s,4096)))goto done;
    zlib_filefunc64_def io={.zopen64_file=io_open,.zread_file=io_read,.zwrite_file=io_write,
        .ztell64_file=io_tell,.zseek64_file=io_seek,.zclose_file=io_close,.zerror_file=io_error,.opaque=&s};
    s.zip=zipOpen2_64(part,APPEND_STATUS_CREATE,NULL,&io);
    if(!s.zip){err=zip_error(&s);goto done;}
    const FSSnapshotSink sink={.entry=begin,.bytes=bytes,.end_file=end};
    FSSnapshotStats stats={0};
    err=fs_snapshot_stream(store,uuid,&sink,stopped,notify,&s,&stats);
    if(!err&&generation&&strcmp(stats.manifest_sha256,generation))err=ESTALE;
    if(!err&&(s.regular||!s.infoSeen))err=EBADMSG;
    /* Even a failure must let MiniZip reclaim the compression/central state;
       avoid emitting an expensive central directory to a doomed output. */
    if(err)s.err=err;
    if(zipClose(s.zip,NULL)!=ZIP_OK&&!err)err=zip_error(&s);
    if(!err&&s.err)err=s.err;
    if(!err&&(fsync(s.fd)<0))err=errno;
    if(!err)err=room(&s,0);
    if(!err&&stopped(&s))err=ECANCELED;
    if(!err&&linkat(s.dir,part,s.dir,slash+1,0))err=errno; /* no-clobber publication */
done:
    if(s.pool){fdp_destroy(s.pool);free(s.pool);}
    if(s.fd>=0)close(s.fd);
    if(created)unlinkat(s.dir,part,0);
    close(s.dir);return err;
}

int FARWriteSnapshotIPAWithWorkers(const char *store,const char *uuid,const char *generation,const char *dest,int compression,uint64_t reserve,unsigned workers,
                        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx) {
    return write_snapshot(store,uuid,generation,dest,compression,reserve,workers,NULL,cancelled,progress,ctx);
}
int FARWriteSnapshotIPAWithLease(const char *store,const char *uuid,const char *generation,const char *dest,int compression,uint64_t reserve,struct FARLease *lease,
                        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx) {
    if (!lease || !lease->slots || !lease->target || !lease->retire) return EINVAL;
    return write_snapshot(store,uuid,generation,dest,compression,reserve,lease->slots,lease,cancelled,progress,ctx);
}
int FARWriteSnapshotIPAForGeneration(const char *store,const char *uuid,const char *generation,const char *dest,int compression,uint64_t reserve,
                        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *context){
    return FARWriteSnapshotIPAWithWorkers(store,uuid,generation,dest,compression,reserve,1,cancelled,progress,context);
}
int FARWriteSnapshotIPA(const char *store,const char *uuid,const char *dest,int compression,uint64_t reserve,
                        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *context){
    return FARWriteSnapshotIPAForGeneration(store,uuid,NULL,dest,compression,reserve,cancelled,progress,context);
}
