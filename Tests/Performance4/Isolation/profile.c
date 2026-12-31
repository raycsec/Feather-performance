/* Linux diagnostic linker wrappers only. No product source or behavior change.
 * Record second-level primitives only while a single-thread import replays.
 * Timings overlap at different layers; never sum parents and children. */
#define _GNU_SOURCE
#define OPENSSL_API_COMPAT 0x10100000L
#include "Stream/FARStreamPlan.h"
#include <zlib.h>
#include <openssl/sha.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#include <stdio.h>
#include <stdint.h>
#include <inttypes.h>
#include <errno.h>
static uint64_t now(void){struct timespec v;clock_gettime(CLOCK_MONOTONIC,&v);return (uint64_t)v.tv_sec*1000000000ull+(uint64_t)v.tv_nsec;}
enum {PLAN,REPLAY,COMMIT,HASH,Z_READ,INFLATE,CRC,PACK,FSYNC,RD,PREAD,WR,ENTRY,N};
static const char *const names[]={"plan","replay","commit","block_or_file_sha","minizip_read","inflate","explicit_crc","compress2","fsync","read","pread","write","entry_metadata"};
static struct{uint64_t ns,bytes,calls;} stats[N];static int active;
static void add(int idx,uint64_t start,uint64_t bytes){int e=errno;stats[idx].ns+=now()-start;stats[idx].calls++;stats[idx].bytes+=bytes;errno=e;}
#define SCOPE(name,id,ret,args,invoke,bytes) \
 extern ret __real_##name args; ret __wrap_##name args { \
 if(!active)return __real_##name invoke;uint64_t tic=now();ret result=__real_##name invoke; \
 add(id,tic,(uint64_t)(bytes));return result; }
extern const FSSnapshotSink *__real_fs_snapshot_import_sink(void);
static const FSSnapshotSink *original;
static int observed_entry(void *ctx,const char *p,int ty,uint32_t m,int64_t mt,uint64_t n,const char *link){
 uint64_t a=now();int r=original->entry(ctx,p,ty,m,mt,n,link);add(ENTRY,a,0);return r;
}
const FSSnapshotSink *__wrap_fs_snapshot_import_sink(void){
 static FSSnapshotSink forwarding;
 original=__real_fs_snapshot_import_sink();forwarding=*original;forwarding.entry=observed_entry;return &forwarding;
}
extern FARResult __real_FARPrepareStream(int,uint64_t,FARProgress,void*,FARStreamPlan**,FARStreamPlanInfo*);
FARResult __wrap_FARPrepareStream(int fd,uint64_t b,FARProgress cb,void *u,FARStreamPlan **p,FARStreamPlanInfo *i){
 uint64_t t=now();FARResult r=__real_FARPrepareStream(fd,b,cb,u,p,i);add(PLAN,t,0);return r;
}
extern FARResult __real_FARReplayStreamWithResume(FARStreamPlan*,unsigned,const FSSnapshotSink*,void*,FARProgress,void*,int*,FARResumeMember,FARReplayStats*);
FARResult __wrap_FARReplayStreamWithResume(FARStreamPlan*p,unsigned c,const FSSnapshotSink*s,void*sc,FARProgress cb,void*u,int*e,FARResumeMember f,FARReplayStats*x){
 uint64_t t=now();active=1;FARResult r=__real_FARReplayStreamWithResume(p,c,s,sc,cb,u,e,f,x);active=0;add(REPLAY,t,0);return r;
}
#include "FSSnapshotImport.h"
extern int __real_fs_snapshot_import_commit(FSSnapshotImport**,FSSnapshotStats*);
int __wrap_fs_snapshot_import_commit(FSSnapshotImport**t,FSSnapshotStats*s){uint64_t a=now();int r=__real_fs_snapshot_import_commit(t,s);add(COMMIT,a,0);return r;}
SCOPE(SHA256_Update,HASH,int,(SHA256_CTX*c,const void*p,size_t n),(c,p,n),n)
SCOPE(unzReadCurrentFile,Z_READ,int,(void*z,void*p,unsigned n),(z,p,n),result>0?result:0)
SCOPE(inflate,INFLATE,int,(z_streamp z,int cmd),(z,cmd),0)
SCOPE(crc32,CRC,uLong,(uLong c,const Bytef*p,uInt n),(c,p,n),n)
SCOPE(compress2,PACK,int,(Bytef*out,uLongf*len,const Bytef*in,uLong n,int level),(out,len,in,n,level),n)
SCOPE(fsync,FSYNC,int,(int fd),(fd),0)
SCOPE(read,RD,ssize_t,(int fd,void*p,size_t n),(fd,p,n),result>0?result:0)
SCOPE(pread,PREAD,ssize_t,(int fd,void*p,size_t n,off_t o),(fd,p,n,o),result>0?result:0)
SCOPE(write,WR,ssize_t,(int fd,const void*p,size_t n),(fd,p,n),result>0?result:0)
__attribute__((destructor)) static void report(void){
 fputs("{",stderr);for(int i=0;i<N;i++)fprintf(stderr,"%s\"%s\":{\"ns\":%"PRIu64",\"bytes\":%"PRIu64",\"calls\":%"PRIu64"}",i?",":"",names[i],stats[i].ns,stats[i].bytes,stats[i].calls);fputs("}\n",stderr);
}
