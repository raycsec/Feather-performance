// Direct ingest of a *preflighted* pinned archive. The producer owns archive
// format/CRC verification; this consumer independently enforces tree shape,
// entry counts, exact logical lengths, chunk integrity and atomic publication.
#include "FSSnapshotImport.h"
#include "../../Utilities/PortablePath/FPPathKey.h"
enum { FI_MAX_ENTRIES=1000000, FI_PATH=4096 };
typedef struct {size_t plen;char last[256];} FIFrame;
typedef struct FIResume FIResume;
struct FSSnapshotImport {
    Job *j;FSSnapshotStats stats;uint64_t expected;
    FIFrame dirs[DEPTH+1];unsigned depth;
    char uuid[37],app[256],active_path[FI_PATH];int info;
    int proto[2];Meta defaults[2];
    FIResume *cp;char leaf[256];uint32_t entry_mode;int64_t entry_mtime;uint64_t entry_size;
    Hash file_hash;uint64_t remaining;size_t buffered;int file,plan_started;
};
static const char *const prototype_name[2]={"import-template-file","import-template-dir"};
static int import_errno(Job *j,int err){fail(j,err);return j->err;}
#include "FSSnapshotCheckpoint.h"
static int fi_make_templates(FSSnapshotImport *t){
    Job *j=t->j;
    for(int i=0;i<2;i++){
        if(i){if(mkdirat(j->stage,prototype_name[i],0700))return import_errno(j,errno);
            t->proto[i]=openat(j->stage,prototype_name[i],DF);
        }else t->proto[i]=openat(j->stage,prototype_name[i],O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0600);
        if(t->proto[i]<0)return import_errno(j,errno);
        struct stat s;if(fstat(t->proto[i],&s))return import_errno(j,errno);
        if(!metadata(j,t->proto[i],j->stage,prototype_name[i],s,&t->defaults[i]))return j->err;
    }
    return 0;
}
static int fi_drop_templates(FSSnapshotImport *t){
    int e=0;
    for(int i=0;i<2;i++)if(t->proto[i]>=0){if(close(t->proto[i])&&!e)e=errno;t->proto[i]=-1;
        if(unlinkat(t->j->stage,prototype_name[i],i?AT_REMOVEDIR:0)&&!e)e=errno;}
    return e;
}
static int fi_close_dir(FSSnapshotImport *t){
    char end='E';if(!t->depth)return import_errno(t->j,EBADMSG);
    if(!raw(t->j,&end,1))return t->j->err;
    t->depth--;t->active_path[t->depth?t->dirs[t->depth-1].plen:0]=0;return 0;
}
static int fi_entry_meta(void *ctx,const char *path,int type,uint32_t mode,int64_t mtime,uint64_t size,const char *link,const Meta *native){
    FSSnapshotImport *t=ctx;if(!t)return EINVAL;Job *j=t->j;
    if(!running(j))return j->err;
    if(t->file||!path||strnlen(path,FI_PATH)>=FI_PATH||!path[0]||t->stats.entries>=t->expected)return import_errno(j,EBADMSG);
    if((type!='D'&&type!='F')||link||mode>0777||(type=='D'&&(mode&0500)!=0500))return import_errno(j,ENOTSUP);
    if((type=='D'&&size)||(type=='F'&&size>j->total-t->stats.logical_bytes))return import_errno(j,EBADMSG);
    const char *slash=strrchr(path,'/'),*leaf=slash?slash+1:path;
    char key[FP_KEY_MAX];
    if(!fp_key(leaf,strlen(leaf),key))return import_errno(j,EINVAL);
    if(!t->stats.entries){
        if(slash||type!='D'||!app_name(leaf))return import_errno(j,EBADMSG);
        strcpy(t->app,leaf);
    }else{
        if(!slash||slash==path)return import_errno(j,EINVAL);
        size_t parent=(size_t)(slash-path);
        while(t->depth&&t->dirs[t->depth-1].plen>parent)if(fi_close_dir(t))return j->err;
        if(!t->depth||t->dirs[t->depth-1].plen!=parent||memcmp(t->active_path,path,parent))return import_errno(j,EINVAL);
        FIFrame *d=&t->dirs[t->depth-1];
        if(d->last[0]){
            // Keep only the previous raw component in each stack frame, not
            // 1 KiB of scratch per nesting level, even for ASCII-only apps.
            char previous[FP_KEY_MAX];
            if(!fp_key(d->last,strlen(d->last),previous)||strcmp(previous,key)>=0)return import_errno(j,EEXIST);
        }
        strcpy(d->last,leaf);
    }
    if(t->depth>DEPTH)return import_errno(j,ELOOP);
    char tag=(char)type,name[256];strcpy(name,leaf);
    int idx=type=='D';Meta m=t->defaults[idx];m.mode=mode;m.sec=(uint64_t)mtime;m.ns=0;
#ifdef __APPLE__
    // A ZIP without native birthtime/security attributes gets real local
    // ownership/protection defaults, not fabricated source metadata. A local
    // birth time later than a backdated modification may be rounded by APFS.
    if((int64_t)m.bsec>=mtime){m.bsec=(uint64_t)mtime;m.bns=0;}
#endif
    if(native)m=*native; // directory import has actual native metadata, not ZIP defaults
    if(!set_meta(j,t->proto[idx],j->stage,prototype_name[idx],tag,&m)||
       !raw(j,&tag,1)||!word(j,name,sizeof(name))||!meta_io(j,&m))return j->err;
    if(type=='D'){
        strcpy(t->active_path,path);t->dirs[t->depth++]=(FIFrame){.plen=strlen(path)};
    }else{
        // This version is only usable if the root Info.plist can be projected.
        if(t->depth==1&&!strcmp(name,"Info.plist")){if(!size||size>4*1024*1024)return import_errno(j,EFBIG);t->info=1;}
        if(!u64(j,&size))return j->err;
        if(t->cp){strcpy(t->leaf,leaf);t->entry_mode=mode;t->entry_mtime=mtime;t->cp->tracking=0;t->cp->offered=0;}
        t->file=1;t->entry_size=t->remaining=size;t->buffered=0;hinit(&t->file_hash);
    }
    t->stats.entries++;return 0;
}
static int fi_entry(void *ctx,const char *path,int type,uint32_t mode,int64_t mtime,uint64_t size,const char *link){
    return fi_entry_meta(ctx,path,type,mode,mtime,size,link,NULL);
}
int fs_snapshot_import_native_entry(FSSnapshotImport *t,const char *path,int fd){
    if(!t||fd<0)return EINVAL;
    Job *j=t->j;struct stat st;Meta m={0};
    if(fstat(fd,&st))return import_errno(j,errno);
    int type=S_ISDIR(st.st_mode)?'D':S_ISREG(st.st_mode)?'F':0;
    if(!type||st.st_size<0||(st.st_mode&07000))return import_errno(j,ENOTSUP);
    if(!metadata(j,fd,-1,NULL,st,&m))return j->err;
    return fi_entry_meta(t,path,type,(uint32_t)m.mode,(int64_t)m.sec,type=='F'?(uint64_t)st.st_size:0,NULL,&m);
}
static int fi_flush(FSSnapshotImport *t){
    if(!t->buffered)return 0;
    size_t n=t->buffered;t->buffered=0;
    const Hash *first=(n==BLOCK && t->entry_size>BLOCK && t->remaining==t->entry_size-BLOCK)?&t->file_hash:NULL;
    if(!save_block(t->j,n,first)||!report(t->j,n))return t->j->err;
    if(t->cp&&t->cp->tracking){
        FIResume *c=t->cp;if(c->blocks>=CP_MAX_BLOCKS)return import_errno(t->j,EOVERFLOW);
        memcpy(c->rec.keys[c->blocks++],t->j->written_block_sha,32);
        c->actual_crc=(uint32_t)crc32(c->actual_crc,t->j->original,(uInt)n);
    }
    return 0;
}
static int fi_bytes(void *ctx,const void *buffer,size_t n){
    FSSnapshotImport *t=ctx;if(!t)return EINVAL;Job *j=t->j;
    if(!running(j))return j->err;
    if(!t->file||n>t->remaining||(!buffer&&n))return import_errno(j,EBADMSG);
    const Byte *p=buffer;while(n){size_t k=BLOCK-t->buffered;if(k>n)k=n;
        memcpy(j->original+t->buffered,p,k);if(t->entry_size>BLOCK)hadd(&t->file_hash,p,k);
        t->buffered+=k;t->remaining-=k;n-=k;p+=k;
        if(t->buffered==BLOCK&&fi_flush(t))return j->err;}
    return 0;
}
static int fi_file_end(void *ctx){
    FSSnapshotImport *t=ctx;if(!t)return EINVAL;Job *j=t->j;
    if(!running(j))return j->err;
    if(!t->file||t->remaining)return import_errno(j,EBADMSG);
    if(fi_flush(t))return j->err;
    Byte h[32];capture_file_digest(j,t->entry_size,&t->file_hash,h);if(!raw(j,h,32))return j->err;
    t->file=0;
    return t->cp&&t->cp->tracking?cp_seal(t,h):0;
}
const FSSnapshotSink *fs_snapshot_import_sink(void){
    static const FSSnapshotSink sink={fi_entry,fi_bytes,fi_file_end};return &sink;
}
int fs_snapshot_import_begin(const char *store,const char *uuid,uint64_t total,uint64_t count,int policy,
                             int (*cancel)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotImport **out){
    if(!out||*out||!store||!uuid_ok(uuid)||!total||total>INT64_MAX||count<2||count>FI_MAX_ENTRIES||policy<0||policy>2)return EINVAL;
    if(cancel&&cancel(ctx))return ECANCELED;
    int root=store_open(store,1);if(root<0)return errno;
    FSSnapshotImport *t=calloc(1,sizeof(*t));if(!t){close(root);return ENOMEM;}
    t->proto[0]=t->proto[1]=-1;t->expected=count;strcpy(t->uuid,uuid);
    Job *j=t->j=job_open(root,FS_CAPTURE,policy,NULL,cancel,progress,ctx,&t->stats);if(!j){free(t);return errno;}
    j->total=total;
    if(!j->err){t->plan_started=1;if(stage_begin(j,uuid))fi_make_templates(t);}
    if(j->err){int e=j->err;(void)fs_snapshot_import_abort(&t);return e;}
    *out=t;return 0;
}
int fs_snapshot_import_abort(FSSnapshotImport **owner){
    if(!owner)return EINVAL;
    FSSnapshotImport *t=*owner;*owner=NULL;if(!t)return 0;
    (void)fi_drop_templates(t);Job *j=t->j;close_stream(j);
    // No directory cleanup until job_open actually acquired the store writer lock.
    // A normal cancel/error is an abort, never a scheduling request. Only
    // abrupt process loss (no abort) leaves a completed checkpoint.
    int e=(t->plan_started&&!reap_stage(j))?(errno?errno:EIO):0;
    int cp_e=t->cp&&t->cp->owned?cp_remove(j,CP_READY,t->cp->rec.seal):0;
    (void)job_close(j);free(t->cp);free(t);return e?e:cp_e;
}
int fs_snapshot_import_commit(FSSnapshotImport **owner,FSSnapshotStats *s){
    if(!owner||!*owner)return EINVAL;
    if(!s){(void)fs_snapshot_import_abort(owner);return EINVAL;}
    FSSnapshotImport *t=*owner;Job *j=t->j;memset(s,0,sizeof(*s));
    if(!j->err&&(!t->info||t->file||!t->depth||t->stats.entries!=t->expected||t->stats.logical_bytes!=j->total))fail(j,EBADMSG);
    while(t->depth&&running(j))if(fi_close_dir(t))break;
    int e=fi_drop_templates(t);if(e)fail(j,e);
    if(!j->err)(void)stage_commit(j,t->uuid,t->app);
    if(j->err){e=j->err;(void)fs_snapshot_import_abort(owner);return e;}
    // A committed version now owns all live references. Checkpoint cleanup is
    // best effort *after* genuine commit; never turn success into data loss.
    if(t->cp&&t->cp->owned)(void)cp_remove(j,CP_READY,t->cp->rec.seal);
    *s=t->stats;*owner=NULL;job_close(j);free(t->cp);free(t);return 0;
}

int fs_snapshot_capture_at(const char *store,const char *uuid,int parent_fd,const char *name,int policy,
                           int (*cancel)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    if(!store||!uuid_ok(uuid)||parent_fd<0||!name||strnlen(name,256)>=256||!app_name(name)||policy<0||policy>2||!s)return EINVAL;
    if(cancel&&cancel(ctx))return ECANCELED;
    memset(s,0,sizeof(*s));char leaf[256];strcpy(leaf,name);
    int parent=fcntl(parent_fd,F_DUPFD_CLOEXEC,0);if(parent<0)return errno;
    struct stat st;if(fstat(parent,&st)){int e=errno;close(parent);return e;}if(!S_ISDIR(st.st_mode)){close(parent);return ENOTDIR;}
    int root=store_open(store,1);if(root<0){int e=errno;close(parent);return e;}
    Job *j=job_open(root,FS_CAPTURE,policy,NULL,cancel,progress,ctx,s);if(!j){int e=errno;close(parent);return e;}
    if(!j->err&&!capture_child(j,parent,leaf,uuid))(void)reap_stage(j);
    close(parent);return job_close(j);
}
