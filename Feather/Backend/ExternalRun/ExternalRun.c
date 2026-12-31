#ifndef __APPLE__
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#endif
#include "ExternalRun.h"
#include "../../Utilities/SignaturePresence/FPSignaturePresence.h"
#include "../../../ThirdPartyNotices/ArchiveIOMiniZip/zip.h"
#include <sys/stat.h>
#ifdef __APPLE__
#include <sys/mount.h>
#else
#include <sys/statvfs.h>
#endif
#include <sys/types.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>
#include <stdio.h>
#include <limits.h>
#include <stdint.h>

static int read_window(void *u,uint64_t at,void *out,size_t n) {
    int fd=*(int*)u; unsigned char *p=out;
    while(n){
        ssize_t r=pread(fd,p,n,(off_t)at);
        if(r<0&&errno==EINTR)continue;
        if(r<=0)return r<0?errno:EIO;
        p+=r;at+=(uint64_t)r;n-=(size_t)r;
    }
    return 0;
}
int fe_run_signature_candidate(const FEAppTree *tree,uint64_t i) {
    int fd=-1;
    if(fe_app_tree_open_file(tree,i,&fd))return 0;
    int res=fp_probe_signature(fe_app_tree_size(tree,i),read_window,&fd)==FP_SIG_CANDIDATE;
    if(fe_app_tree_check_file(tree,i,fd))res=0;
    close(fd);return res;
}
static uint32_t word(const unsigned char *p,int be) {
    return be?((uint32_t)p[0]<<24)|((uint32_t)p[1]<<16)|((uint32_t)p[2]<<8)|p[3]:
      ((uint32_t)p[3]<<24)|((uint32_t)p[2]<<16)|((uint32_t)p[1]<<8)|p[0];
}
static uint64_t wide(const unsigned char *p,int be){
    return be?((uint64_t)word(p,1)<<32)|word(p+4,1):((uint64_t)word(p+4,0)<<32)|word(p,0);
}
static int thin(int fd,uint64_t at,uint64_t len) {
    unsigned char h[32],c[24];
    if(len<28||read_window(&fd,at,h,28))return EBADMSG;
    uint32_t m=word(h,1);
    int be=m==0xfeedface||m==0xfeedfacf;
    int is64=m==0xfeedfacf||m==0xcffaedfe;
    if(!be && m!=0xcefaedfe && m!=0xcffaedfe)return EBADMSG;
    uint64_t header=is64?32:28, n=word(h+16,be), bytes=word(h+20,be);
    if(header>len||bytes>len-header||bytes>(32u<<20)||n>65536||n>bytes/8)return EBADMSG;
    uint64_t off=header;
    for(uint64_t i=0;i<n;i++){
        if(off>header+bytes||header+bytes-off<8||read_window(&fd,at+off,c,8))return EBADMSG;
        uint32_t cmd=word(c,be), size=word(c+4,be);
        if(size<8||size>header+bytes-off)return EBADMSG;
        if(cmd==0x21||cmd==0x2c){
            if(size!=(cmd==0x21?20:24)||read_window(&fd,at+off,c,size))return EBADMSG;
            uint64_t start=word(c+8,be), amount=word(c+12,be);
            if(start>len||amount>len-start)return EBADMSG;
            if(word(c+16,be)!=0)return ENOTSUP;
        }
        off+=size;
    }
    return off==header+bytes?0:EBADMSG;
}
static int executable_unencrypted(int fd,uint64_t sz) {
    unsigned char h[8],a[32];
    if(sz<4)return 0;
    if(read_window(&fd,0,h,4))return EIO;
    uint32_t m=word(h,1);
    if(m==0xfeedface||m==0xfeedfacf||m==0xcefaedfe||m==0xcffaedfe)return thin(fd,0,sz);
    if(m!=0xcafebabe&&m!=0xcafebabf&&m!=0xbebafeca&&m!=0xbfbafeca)return 0;
    if(sz<8||read_window(&fd,0,h,8))return EBADMSG;
    int be=m==0xcafebabe||m==0xcafebabf,w=m==0xcafebabf||m==0xbfbafeca;
    uint32_t n=word(h+4,be),stride=w?32:20;
    uint64_t table=8+(uint64_t)n*stride;
    if(!n||n>64||table>sz)return EBADMSG;
    uint64_t starts[64],ends[64];
    for(uint32_t i=0;i<n;i++){
        if(read_window(&fd,8+(uint64_t)i*stride,a,stride))return EBADMSG;
        uint64_t base=w?wide(a+8,be):word(a+8,be),len=w?wide(a+16,be):word(a+12,be);
        if(base<table||base>sz||len>sz-base)return EBADMSG;
        for(unsigned j=0;j<i;j++)if(base<ends[j]&&starts[j]<base+len)return EBADMSG;
        starts[i]=base;ends[i]=base+len;
        int rc=thin(fd,base,len);if(rc)return rc;
    }
    return 0;
}
static int inspect_code(const FEAppTree *tree,fe_app_cancel_cb stop,void *ctx,uint64_t *bytes,int requireCandidate) {
    if(!tree||!bytes)return EINVAL;
    *bytes=0;
    for(uint64_t i=0;i<fe_app_tree_count(tree);i++){
        if(stop&&stop(ctx))return ECANCELED;
        if(!S_ISREG(fe_app_tree_mode(tree,i)))continue;
        int fd=-1,rc=fe_app_tree_open_file(tree,i,&fd);
        if(rc)return rc;
        uint64_t size=fe_app_tree_size(tree,i);
        unsigned char m[4];
        if(size>=4){
            rc=read_window(&fd,0,m,4);
            uint32_t magic=rc?0:word(m,1);
            if(magic==0xfeedface||magic==0xfeedfacf||magic==0xcefaedfe||magic==0xcffaedfe||
               magic==0xcafebabe||magic==0xcafebabf||magic==0xbebafeca||magic==0xbfbafeca){
                if(*bytes>UINT64_MAX-size)rc=EOVERFLOW;else *bytes+=size;
                // Fail closed for any direct install, including undeclared/nested native
                // images. This detects missing/incomplete signature structures; only
                // iOS can decide certificate trust, integrity, and install eligibility.
                if(!rc && requireCandidate && fp_probe_signature(size,read_window,&fd)!=FP_SIG_CANDIDATE)rc=ENOTSUP;
            }
        }
        if(!rc)rc=executable_unencrypted(fd,size);
        if(!rc)rc=fe_app_tree_check_file(tree,i,fd);
        close(fd);if(rc)return rc;
    }
    return fe_app_tree_validate(tree,stop,ctx);
}
int fe_run_signing_bytes(const FEAppTree *tree,fe_app_cancel_cb stop,void *ctx,uint64_t *bytes){
    return inspect_code(tree,stop,ctx,bytes,0);
}
int fe_run_check_signed_candidate(const FEAppTree *tree,fe_app_cancel_cb stop,void *ctx){
    uint64_t bytes=0;
    int rc=inspect_code(tree,stop,ctx,&bytes,1);
    return !rc&&!bytes?ENOTSUP:rc;
}
int fe_run_check_unencrypted(const FEAppTree *tree,fe_app_cancel_cb stop,void *ctx){
    uint64_t bytes=0;return fe_run_signing_bytes(tree,stop,ctx,&bytes);
}

typedef struct {
    int fd,err;
    uint64_t reserve,untilCheck;
    fe_app_cancel_cb stop;
    void *ctx;
} Output;
static int space(Output *o,uint64_t need){
#ifdef __APPLE__
    struct statfs s;if(fstatfs(o->fd,&s))return errno;
    uint64_t blocks=s.f_bavail,unit=s.f_bsize;
#else
    struct statvfs s;if(fstatvfs(o->fd,&s))return errno;
    uint64_t blocks=s.f_bavail,unit=s.f_frsize;
#endif
    if(!unit)return EIO;
    uint64_t free=blocks>UINT64_MAX/unit?UINT64_MAX:blocks*unit;
    if(free<o->reserve||free-o->reserve<need)return ENOSPC;
    o->untilCheck=free-o->reserve;
    if(o->untilCheck>(1u<<20))o->untilCheck=(1u<<20);
    return 0;
}
static voidpf ZCALLBACK io_open(voidpf p,const void *path,int mode){
    (void)path;(void)mode;Output *o=p;int fd=dup(o->fd);
    if(fd<0){o->err=errno;return NULL;}
    FILE *f=fdopen(fd,"r+b");if(!f){o->err=errno;close(fd);}return f;
}
static uLong ZCALLBACK io_read(voidpf p,voidpf f,void *b,uLong n){(void)p;return fread(b,1,n,f);}
static uLong ZCALLBACK io_write(voidpf p,voidpf f,const void *b,uLong n){
    Output *o=p;if(o->err)return 0;
    if(n>o->untilCheck){
        if(o->stop&&o->stop(o->ctx)){o->err=ECANCELED;return 0;}
        if((o->err=space(o,n)))return 0;
    }
    o->untilCheck=n>=o->untilCheck?0:o->untilCheck-n;
    size_t actual=fwrite(b,1,n,f);if(actual<n)o->err=errno?errno:EIO;
    return actual;
}
static ZPOS64_T ZCALLBACK io_tell(voidpf p,voidpf f){off_t off=ftello(f);if(off<0)((Output*)p)->err=errno;return (ZPOS64_T)off;}
static long ZCALLBACK io_seek(voidpf p,voidpf f,ZPOS64_T off,int origin){
    int whence=origin==ZLIB_FILEFUNC_SEEK_SET?SEEK_SET:origin==ZLIB_FILEFUNC_SEEK_CUR?SEEK_CUR:SEEK_END;
    if(off>INT64_MAX){((Output*)p)->err=EOVERFLOW;return -1;}
    if(fseeko(f,(off_t)off,whence)){((Output*)p)->err=errno;return -1;}return 0;
}
static int ZCALLBACK io_close(voidpf p,voidpf f){if(fclose(f)){((Output*)p)->err=errno?errno:EIO;return -1;}return 0;}
static int ZCALLBACK io_error(voidpf p,voidpf f){return ((Output*)p)->err||ferror(f);}
static int name_ok(const char *s){
    size_t n=s?strlen(s):0;
    if(n<=4||n>255||strcasecmp(s+n-4,".app"))return 0;
    for(size_t i=0;i<n;i++)if((unsigned char)s[i]<32||s[i]=='/'||s[i]=='\\'||s[i]==':')return 0;
    return 1;
}
static int outside_source(const FEAppTree *tree,int dir){
    int root=-1;if(fe_app_tree_open_entry(tree,0,&root))return 0;
#ifdef __APPLE__
    char input[PATH_MAX],output[PATH_MAX];
    if(fcntl(root,F_GETPATH,input)==0&&fcntl(dir,F_GETPATH,output)==0){
        size_t n=strlen(input);int ok=strncmp(input,output,n)!=0||(output[n]!='/'&&output[n]!=0);
        close(root);return ok;
    }
#endif
    struct stat base,here,up;
    if(fstat(root,&base)){close(root);return 0;}close(root);
    int current=dup(dir),ok=0;
    if(current<0)return 0;
    for(unsigned i=0;i<512;i++){
        if(fstat(current,&here)||(base.st_dev==here.st_dev&&base.st_ino==here.st_ino))break;
        int next=openat(current,"..",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
        if(next<0)break;
        close(current);current=next;
        if(fstat(current,&up))break;
        if(here.st_dev==up.st_dev&&here.st_ino==up.st_ino){ok=1;break;}
    }
    close(current);return ok;
}
int fe_run_package_staged(const FEAppTree *tree,const FEAppTree *original,const char *name,const char *workspace,uint64_t reserve,int compression,
                   fe_app_cancel_cb stop,fe_app_progress_cb progress,void *ctx){
    if(!tree||!name_ok(name)||!workspace||compression<0||compression>9)return EINVAL;
    int rc=fe_app_tree_validate_portable_metadata(tree,stop,ctx);if(rc)return rc;
    int dir=open(workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if(dir<0)return errno;
    struct stat owner;
    if(fstat(dir,&owner)||owner.st_uid!=geteuid()||(owner.st_mode&0777)!=0700){close(dir);return EACCES;}
    if(!outside_source(tree,dir)){close(dir);return EINVAL;}
    Output o={.fd=-1,.reserve=reserve,.stop=stop,.ctx=ctx};
    int created=0;zipFile zip=NULL; unsigned char *buffer=NULL;
    uint64_t total=fe_app_tree_bytes(tree),count=fe_app_tree_count(tree),done=0,meta=4096;
    if(total>INT64_MAX){rc=EFBIG;goto cleanup;}
    for(uint64_t i=0;i<count;i++){
        const char *path=fe_app_tree_path(tree,i);if(!path){rc=EBADMSG;goto cleanup;}
        uint64_t n=strlen(path)+strlen(name)+256;
        if(n>4096||meta>64u*1024*1024-n){rc=EFBIG;goto cleanup;}
        meta+=n;
    }
    o.fd=openat(dir,".package.partial",O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0600);
    if(o.fd<0){rc=errno;goto cleanup;}created=1;
    if(compression==0&&total>UINT64_MAX-meta){rc=EOVERFLOW;goto cleanup;}
    if((rc=space(&o,compression==0?total+meta:meta)))goto cleanup;
    zlib_filefunc64_def io={.zopen64_file=io_open,.zread_file=io_read,.zwrite_file=io_write,
       .ztell64_file=io_tell,.zseek64_file=io_seek,.zclose_file=io_close,.zerror_file=io_error,.opaque=&o};
    zip=zipOpen2_64("ignored",APPEND_STATUS_CREATE,NULL,&io);
    if(!zip){rc=o.err?o.err:EIO;goto cleanup;}
    buffer=malloc(256u<<10);if(!buffer){rc=ENOMEM;goto cleanup;}
    if(progress)progress(ctx,0,(int64_t)total);
    // The root is represented explicitly below, independent of the tree's root entry.
    for(uint64_t i=0;i<count;i++){
        if(stop&&stop(ctx)){rc=ECANCELED;break;}
        const char *relative=fe_app_tree_path(tree,i);
        uint32_t mode=fe_app_tree_output_mode(tree,i,original);
        int d=S_ISDIR(mode);
        if(!d&&!S_ISREG(mode)){rc=EBADMSG;break;}
        char member[4096];int len=snprintf(member,sizeof(member),"Payload/%s%s%s%s",name,*relative?"/":"",relative,d?"/":"");
        if(len<=0||(size_t)len>=sizeof(member)){rc=ENAMETOOLONG;break;}
        uint64_t size=fe_app_tree_size(tree,i);
        int method=d||!compression?0:Z_DEFLATED;
        zip_fileinfo info={0};info.dosDate=(1u<<21)|(1u<<16);
        info.external_fa=((uLong)(mode&(S_IFMT|0777))<<16)|(d?0x10:0);
        int large=size>=UINT32_MAX||(method&&size>=UINT32_MAX-(8u<<20));
        if(zipOpenNewFileInZip4_64(zip,member,&info,NULL,0,NULL,0,NULL,method,method?compression:0,0,-MAX_WBITS,DEF_MEM_LEVEL,Z_DEFAULT_STRATEGY,NULL,0,(3u<<8)|45,1u<<11,large)!=ZIP_OK){rc=o.err?o.err:EIO;break;}
        if(!d){
            int fd=-1;rc=fe_app_tree_open_file(tree,i,&fd);
            uint64_t at=0;
            while(!rc&&at<size){
                if(stop&&stop(ctx)){rc=ECANCELED;break;}
                unsigned n=(size-at)>(256u<<10)?(256u<<10):(unsigned)(size-at);
                rc=read_window(&fd,at,buffer,n);if(rc)break;
                if(zipWriteInFileInZip(zip,buffer,n)!=ZIP_OK){rc=o.err?o.err:EIO;break;}
                at+=n;done+=n;
                if(progress)progress(ctx,(int64_t)done,(int64_t)total);
            }
            if(!rc)rc=fe_app_tree_check_file(tree,i,fd);
            if(fd>=0)close(fd);
        }
        if(zipCloseFileInZip(zip)!=ZIP_OK&&!rc)rc=o.err?o.err:EIO;
        if(rc)break;
    }
    if(!rc&&done!=total)rc=EBADMSG;
    if(!rc)rc=fe_app_tree_validate_portable_metadata(tree,stop,ctx);
    if(rc)o.err=rc;
    if(zipClose(zip,NULL)!=ZIP_OK&&!rc)rc=o.err?o.err:EIO;
    zip=NULL;
    if(!rc&&o.err)rc=o.err;
    if(!rc&&fsync(o.fd))rc=errno;
    if(!rc)rc=space(&o,0);
    if(!rc&&stop&&stop(ctx))rc=ECANCELED;
    if(!rc&&linkat(dir,".package.partial",dir,"Package.ipa",0))rc=errno;
cleanup:
    if(zip){o.err=rc?rc:EIO;zipClose(zip,NULL);}
    free(buffer);if(o.fd>=0)close(o.fd);
    if(created)unlinkat(dir,".package.partial",0);
    close(dir);return rc;
}

int fe_run_package(const FEAppTree *tree,const char *name,const char *workspace,uint64_t reserve,
                   int compression,fe_app_cancel_cb stop,fe_app_progress_cb progress,void *ctx) {
    return fe_run_package_staged(tree,NULL,name,workspace,reserve,compression,stop,progress,ctx);
}
