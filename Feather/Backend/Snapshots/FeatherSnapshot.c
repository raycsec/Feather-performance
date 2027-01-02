// Private unpacked snapshot store. Format and recovery: Tests/Snapshots/README.md.
#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include "FeatherSnapshot.h"
#include "FSSnapshotCodec.h"
#include "../../Utilities/ArchiveIO/FeatherMemoryBudget.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/xattr.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#include <sys/attr.h>
#include <TargetConditionals.h>
typedef CC_SHA256_CTX Hash;
#define hinit(h) CC_SHA256_Init(h)
#define hadd(h,b,n) CC_SHA256_Update(h,b,(CC_LONG)(n))
#define hend(h,b) CC_SHA256_Final(b,h)
#define MT(s) ((s).st_mtimespec)
#define CT(s) ((s).st_ctimespec)
#else
#define OPENSSL_API_COMPAT 0x10100000L
#include <openssl/sha.h>
#include <sys/syscall.h>
typedef SHA256_CTX Hash;
#define hinit(h) SHA256_Init(h)
#define hadd(h,b,n) SHA256_Update(h,b,n)
#define hend(h,b) SHA256_Final(b,h)
#define MT(s) ((s).st_mtim)
#define CT(s) ((s).st_ctim)
#endif

size_t fs_snapshot_stats_size(void){return sizeof(FSSnapshotStats);}

enum { BLOCK=1024*1024, DEPTH=96, MAXSPAN=96, RESERVE=32*1024*1024 };
static const int DF=O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC;
static const int RF=O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC;
static const int WF=O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW|O_CLOEXEC;
typedef unsigned char Byte;
typedef struct {struct stat marker; size_t n; Byte key[32];} VerifiedObject;
typedef struct {
    int root,objects,hints,stage,refs,added,err,op,encode,shards[16],restore_check; Byte dirty[16]; VerifiedObject base_cache;
    int (*cancel)(void *); void (*progress)(void *,int64_t,int64_t); void *ctx;
    FSSnapshotStats *s; const FSSnapshotSink *sink;
    int (*catalog_add)(void *,const char *,char,uint64_t,int64_t,uint64_t,const char *,uint64_t,const Byte *);
    void *catalog_ctx; Hash body_hash; int hashing_body;
    FILE *mf,*audit; Hash mh; uint64_t total,manifest_written; size_t path_len;
    Byte original[BLOCK],base[BLOCK],patch[BLOCK],recipe[BLOCK/8],written_block_sha[32]; char path[(DEPTH+2)*256];
} Job;
static int fail(Job *j,int e){if(!j->err)j->err=e?e:EIO;return 0;}
static int bad(Job *j,int check){
    if(!j->err&&j->op==FS_RESTORE)j->restore_check=check;
    return fail(j,EBADMSG);
}
static int running(Job *j){return !j->err&&(!(j->cancel&&j->cancel(j->ctx))||fail(j,ECANCELED));}
static int hexchar(int c){return (c>='a'&&c<='f')||(c>='0'&&c<='9');}
static int uuid_ok(const char *s){
    if(!s||strlen(s)!=36)return 0;
    for(int i=0;i<36;i++)if(i==8||i==13||i==18||i==23){if(s[i]!='-')return 0;}else if(!hexchar(s[i]))return 0;
    return 1;
}
static int component(const char *s){return *s&&strcmp(s,".")&&strcmp(s,"..")&&!strchr(s,'/')&&strlen(s)<=255;}
static int app_name(const char *s){size_t n=strlen(s);return component(s)&&n>4&&!strcasecmp(s+n-4,".app");}
static int safe_target(const char *s){
    if(!*s||*s=='/')return 0;
    for(const char *p=s;*p;){const char *q=strchr(p,'/');size_t n=q?(size_t)(q-p):strlen(p);
        if(n==2&&p[0]=='.'&&p[1]=='.')return 0;
        if(!q)break;
        p=q+1;}return 1;
}
static void sha(const void *p,size_t n,Byte out[32]){Hash h;hinit(&h);hadd(&h,p,n);hend(&h,out);}
static void hex(const Byte *key,char n[65]){static const char h[]="0123456789abcdef";
    for(int i=0;i<32;i++){n[2*i]=h[key[i]>>4];n[2*i+1]=h[key[i]&15];}n[64]=0;}
static int unhex(const char *s,Byte key[32]){
    if(strlen(s)!=64)return 0;
    for(int i=0;i<32;i++){int a=s[2*i],b=s[2*i+1];if(!hexchar(a)||!hexchar(b))return 0;
        key[i]=(Byte)(((a<='9'?a-'0':a-'a'+10)<<4)|(b<='9'?b-'0':b-'a'+10));}return 1;
}
static int readn(int fd,void *b,size_t n){while(n){ssize_t k=read(fd,b,n);if(k<0&&errno==EINTR)continue;
    if(k<=0){if(!k)errno=EIO;return 0;}b=(Byte*)b+k;n-=(size_t)k;}return 1;}
static int writen(int fd,const void *b,size_t n){while(n){ssize_t k=write(fd,b,n);if(k<0&&errno==EINTR)continue;
    if(k<=0){if(!k)errno=EIO;return 0;}b=(const Byte*)b+k;n-=(size_t)k;}return 1;}
static int durable(int fd){
#ifdef __APPLE__
    if(!fcntl(fd,F_FULLFSYNC))return 1;
    if(errno!=EINVAL&&errno!=ENOTSUP&&errno!=ENOTTY)return 0;
#endif
    return !fsync(fd);
}
static int rename_excl(int a,const char *an,int b,const char *bn){
#ifdef __APPLE__
    return renameatx_np(a,an,b,bn,RENAME_EXCL);
#else
    return (int)syscall(SYS_renameat2,a,an,b,bn,1);
#endif
}
static int room(Job *j,int fd,uint64_t bytes){
    struct statvfs s;if(fstatvfs(fd,&s))return fail(j,errno);
    uint64_t u=s.f_frsize?s.f_frsize:s.f_bsize,available=s.f_bavail;
#ifdef FEATHER_SNAPSHOT_TEST_CAPACITY
    extern uint64_t fs_test_available_bytes(void);
    if(u&&fs_test_available_bytes()/u<available)available=fs_test_available_bytes()/u;
#endif
    return (u&&bytes<=INT64_MAX&&(bytes+RESERVE+u-1)/u<=available)||fail(j,ENOSPC);
}
static int mk(int fd,const char *s){if(mkdirat(fd,s,0700)&&errno!=EEXIST)return -1;return openat(fd,s,DF);}
static DIR *list(int fd){int v=openat(fd,".",DF);if(v<0)return NULL;DIR *dir=fdopendir(v);if(!dir)close(v);return dir;}
static struct dirent *next_entry(DIR *d){struct dirent *v;do{errno=0;v=readdir(d);}
    while(v&&(!strcmp(v->d_name,".")||!strcmp(v->d_name,"..")));return v;}
static int erase(int parent,const char *name,int depth){
    if(depth>DEPTH+4){errno=ELOOP;return 0;}
    struct stat s;if(fstatat(parent,name,&s,AT_SYMLINK_NOFOLLOW))return errno==ENOENT;
    if(!S_ISDIR(s.st_mode))return !unlinkat(parent,name,0);
    int fd=openat(parent,name,DF);if(fd<0)return 0;
    int ok=!fchmod(fd,0700);DIR *d=ok?list(fd):NULL;if(!d)ok=0;
    while(ok){struct dirent *v=next_entry(d);if(!v){ok=!errno;break;}ok=erase(fd,v->d_name,depth+1);}
    int e=errno;if(d)closedir(d);close(fd);if(!ok){errno=e;return 0;}return !unlinkat(parent,name,AT_REMOVEDIR);
}
static int shard(Job *j,const Byte key[32],int create){int i=key[0]>>4,d=j->shards[i];
    if(d<0){char n[3];snprintf(n,sizeof(n),"%02x",i);d=create?mk(j->objects,n):openat(j->objects,n,DF);j->shards[i]=d;}return d;}
static int same_marker(struct stat a,struct stat b){
    return a.st_dev==b.st_dev&&a.st_ino==b.st_ino&&a.st_mode==b.st_mode&&a.st_size==b.st_size&&
        CT(a).tv_sec==CT(b).tv_sec&&CT(a).tv_nsec==CT(b).tv_nsec&&MT(a).tv_sec==MT(b).tv_sec&&MT(a).tv_nsec==MT(b).tv_nsec;
}
/* When put() already hashed a complete block, exact byte equality with that
   block is an equally strong proof for a same-length raw CAS hit. Encoded
   objects are strictly shorter than their raw form; legacy reads, partial
   recipes and packed input always go through the ordinary verified decoder. */
static int load_or_match(Job *j,const Byte key[32],Byte *p,size_t *n,VerifiedObject *cache,
                         const Byte *expected,size_t expected_n){
    char name[65];hex(key,name);int dir=shard(j,key,0);if(dir<0)return fail(j,errno);
    struct stat prior;
    if(cache&&cache->n&&!memcmp(key,cache->key,32)&&
       !fstatat(dir,name,&prior,AT_SYMLINK_NOFOLLOW)&&same_marker(prior,cache->marker)){
        *n=cache->n;return !expected || (expected_n==*n&&!memcmp(p,expected,*n)) || fail(j,EBADMSG);
    }
    int fd=openat(dir,name,RF);if(fd<0)return fail(j,errno);
    struct stat s;int ok=!fstat(fd,&s)||fail(j,errno);
    if(ok)ok=S_ISREG(s.st_mode)&&s.st_size>0&&s.st_size<=BLOCK&&!(s.st_mode&0222);
    if(ok)ok=readn(fd,p,*n=(size_t)s.st_size)||fail(j,errno);
    if(ok&&expected&&*n==expected_n&&(*n<sizeof(fsc_magic)||memcmp(p,fsc_magic,sizeof(fsc_magic)))){
        // Preserve the original packed/legacy ambiguity rule for *all*
        // magic-prefixed inputs, even when disk length happens to match.
        if(memcmp(p,expected,*n))ok=fail(j,EBADMSG);
    }else if(ok){
        int code=fsc_unpack(p,*n,key,n,sha);
        if(code)ok=code==EBADMSG?bad(j,FS_CHECK_OBJECT):fail(j,code);
        else if(expected&&(*n!=expected_n||memcmp(p,expected,*n)))ok=fail(j,EBADMSG);
    }
    struct stat after;
    if(ok)ok=(!fstat(fd,&after)||fail(j,errno))&&same_marker(s,after);
    if(ok&&cache){cache->marker=after;memcpy(cache->key,key,32);cache->n=*n;}
    close(fd);return ok||bad(j,FS_CHECK_OBJECT);
}
static int load_cached(Job *j,const Byte key[32],Byte *p,size_t *n,VerifiedObject *cache){
    return load_or_match(j,key,p,n,cache,NULL,0);
}
static int load_obj(Job *j,const Byte key[32],Byte *p,size_t *n){
    return load_cached(j,key,p,n,p==j->base?&j->base_cache:NULL);
}
static int reference(Job *j,const Byte key[32],int create){
    char n[65];hex(key,n);int dir=shard(j,key,0);if(dir<0)return fail(j,errno);
    if(create){if(!linkat(dir,n,j->refs,n,0))return 1;if(errno!=EEXIST)return fail(j,errno);}
    struct stat a,b;
    if(fstatat(dir,n,&a,AT_SYMLINK_NOFOLLOW)||fstatat(j->refs,n,&b,AT_SYMLINK_NOFOLLOW))
        return errno==ENOENT?bad(j,FS_CHECK_REFERENCE):fail(j,errno);
    return (S_ISREG(a.st_mode)&&!(a.st_mode&0222)&&a.st_dev==b.st_dev&&a.st_ino==b.st_ino)||bad(j,FS_CHECK_REFERENCE);
}
static int put(Job *j,const Byte *p,size_t n,const Byte key[32]){
    char name[65];hex(key,name);int dir=shard(j,key,1);if(dir<0)return fail(j,errno);
    struct stat s;if(!fstatat(dir,name,&s,AT_SYMLINK_NOFOLLOW)){
        size_t len=0;return load_or_match(j,key,j->base,&len,&j->base_cache,p,n)&&reference(j,key,1);
    }
    if(errno!=ENOENT)return fail(j,errno);
    Byte *encoded=NULL;size_t stored=n;int allow=j->encode;
#if defined(__APPLE__) && TARGET_OS_IOS && !TARGET_OS_SIMULATOR
    // Optional bounded encoder scratch (~one block plus zlib state) never
    // takes priority over completion under memory pressure.
    if(allow&&n>=FSC_MIN&&FMBAvailableBytes()<UINT64_C(64)*1024*1024)allow=0;
#endif
    if(allow==1&&!fsc_obvious_repeat(p,n))allow=0;
    int packed=fsc_pack(p,n,key,allow!=0,&encoded,&stored);
    if(packed&&allow==1&&stored*100>n*35){free(encoded);encoded=NULL;stored=n;packed=0;}
    if(!room(j,dir,stored+4096)){free(encoded);return 0;}
    int fd=openat(j->stage,"pending",WF,0600);if(fd<0){int e=errno;free(encoded);return fail(j,e);}
    int ok=writen(fd,packed?encoded:p,stored)&&!fchmod(fd,0400)&&durable(fd);free(encoded);if(close(fd))ok=0;
    if(!ok||linkat(j->stage,"pending",j->added,name,0)||rename_excl(j->stage,"pending",dir,name))return fail(j,errno);
    j->dirty[key[0]>>4]=1;j->s->new_payload_bytes+=n;j->s->new_stored_bytes+=stored;return reference(j,key,1);
}
// A manifest is an endian-stable length-bounded stream, not a serialized struct.
static int raw(Job *j,void *p,size_t n){if(j->err)return 0;
    if(j->op==FS_CAPTURE){uint64_t now=j->manifest_written+n;
        if((now>>17)!=(j->manifest_written>>17)&&!room(j,j->stage,256*1024))return 0;
        j->manifest_written=now;}
    size_t k=j->op==FS_CAPTURE?fwrite(p,1,n,j->mf):fread(p,1,n,j->mf);if(k!=n)return (j->op==FS_CAPTURE||ferror(j->mf))?fail(j,errno):bad(j,FS_CHECK_MANIFEST);
    hadd(&j->mh,p,n);if(j->hashing_body)hadd(&j->body_hash,p,n);return 1;}
static int u64(Job *j,uint64_t *v){Byte b[8]={0};if(j->op==FS_CAPTURE)for(int i=0;i<8;i++)b[i]=(Byte)(*v>>(8*i));
    if(!raw(j,b,8))return 0;
    if(j->op!=FS_CAPTURE){*v=0;for(int i=7;i>=0;i--)*v=(*v<<8)|b[i];}return 1;}
static int word(Job *j,char *s,size_t cap){uint64_t n=j->op==FS_CAPTURE?strlen(s):0;
    if(!u64(j,&n)||n>=cap||!raw(j,s,(size_t)n)||memchr(s,0,(size_t)n))return fail(j,EBADMSG);
    s[n]=0;return 1;}
static int report(Job *j,size_t n){
    if(j->s->logical_bytes>INT64_MAX-n)return fail(j,EOVERFLOW);
    j->s->logical_bytes+=n;if(j->progress)j->progress(j->ctx,(int64_t)j->s->logical_bytes,(int64_t)j->total);return running(j);
}
#include "FSSnapshotBlocks.h"
#include "FSSnapshotTree.h"
#include "FSSnapshotTransactions.h"

#include "FSSnapshotCatalog.h"

#include "FSSnapshotImportCore.h"
