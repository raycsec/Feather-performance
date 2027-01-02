// Store-wide flock: concurrent shared readers; exclusive transaction/GC. A
// committed immutable manifest owns exactly one reference link per used extent.
static int begin_stream(Job *j,int fd,const char *uuid){
    j->mf=fdopen(fd,j->op==FS_CAPTURE?"wb":"rb");if(!j->mf){close(fd);return fail(j,errno);}
    hinit(&j->mh);char magic[8]="FSOBJ01",id[37]={0};memcpy(id,uuid,36);
    if(!raw(j,magic,8)||memcmp(magic,"FSOBJ01",8)||!raw(j,id,36)||memcmp(id,uuid,36)||!u64(j,&j->total)||j->total>INT64_MAX)return fail(j,EBADMSG);
    return 1;
}
static void close_stream(Job *j){if(j->mf){fclose(j->mf);j->mf=NULL;}if(j->refs>=0){close(j->refs);j->refs=-1;}}
static int restore_capacity(Job *j,int version,int dst,const char *uuid);
static int replay(Job *j,int dir,int dst,const char *uuid){
    if((j->refs=openat(dir,"refs",DF))<0)return fail(j,errno);
    int m=openat(dir,"manifest",RF);if(m<0)return fail(j,errno);
    struct stat s;if(fstat(m,&s)){int e=errno;close(m);return fail(j,e);}
    if(!S_ISREG(s.st_mode)||s.st_size<52){close(m);return bad(j,FS_CHECK_MANIFEST);}
    j->s->manifest_bytes=(uint64_t)s.st_size;
    char type=0;if(!begin_stream(j,m,uuid)||(j->op==FS_RESTORE&&!restore_capacity(j,dir,dst,uuid))||
        !raw(j,&type,1)||!replay_node(j,dst,type,0))return 0;
    Byte got[32],expected[32];hend(&j->mh,got);
    int tail=fgetc(j->mf);if(ferror(j->mf))return fail(j,errno);
    if(tail!=EOF||j->s->logical_bytes!=j->total)return bad(j,FS_CHECK_MANIFEST);
    int f=openat(dir,"seal",RF);if(f<0)return fail(j,errno);
    int ok=!fstat(f,&s)||fail(j,errno);
    if(ok)ok=S_ISREG(s.st_mode)&&s.st_size==32&&(readn(f,expected,32)||fail(j,errno))&&!memcmp(got,expected,32);
    close(f);if(ok)hex(got,j->s->manifest_sha256);
    return ok||bad(j,FS_CHECK_MANIFEST);
}
static int reap_stage(Job *j){
    int stage=openat(j->root,".stage",DF);if(stage<0)return errno==ENOENT;
    int sr=openat(stage,"refs",DF);if(sr<0&&errno!=ENOENT){close(stage);return 0;}
    int a=openat(stage,"added",DF),ok=1;
    if(a<0){ok=errno==ENOENT;}else{
        DIR *d=list(a);if(!d)ok=0;
        while(ok){struct dirent *v=next_entry(d);if(!v){ok=!errno;break;}
            Byte key[32];struct stat x,y;if(!unhex(v->d_name,key)||fstatat(a,v->d_name,&x,AT_SYMLINK_NOFOLLOW)){ok=0;break;}
            int dir=shard(j,key,0);if(dir<0||fstatat(dir,v->d_name,&y,AT_SYMLINK_NOFOLLOW)){if(errno!=ENOENT)ok=0;continue;}
            // Count EXACT known links, never "at most 3". A power loss may
            // retain a durable checkpoint pin but lose the unpublished ref.
            // That third link belongs to the checkpoint, not to this stage.
            if(y.st_dev==x.st_dev&&y.st_ino==x.st_ino){
                nlink_t known=2;struct stat r;
                if(sr>=0){if(!fstatat(sr,v->d_name,&r,AT_SYMLINK_NOFOLLOW)){
                        if(r.st_dev!=y.st_dev||r.st_ino!=y.st_ino){ok=0;errno=EBADMSG;break;}
                        known++;
                    }else if(errno!=ENOENT){ok=0;break;}}
                if(y.st_nlink==known&&unlinkat(dir,v->d_name,0))ok=0;
            }
        }if(d)closedir(d);close(a);
    }if(sr>=0)close(sr);close(stage);return ok&&erase(j->root,".stage",0);
}
static uint64_t lo64(const Byte *b){uint64_t v=0;for(int i=7;i>=0;i--)v=(v<<8)|b[i];return v;}
static void pack64(Byte *p,uint64_t n){for(int i=0;i<8;i++)p[i]=(Byte)(n>>(8*i));}
static void summary_digest(const char *uuid,const Byte seal[32],const Byte *b,size_t len,Byte out[32]){
    Hash h;hinit(&h);hadd(&h,uuid,36);hadd(&h,seal,32);hadd(&h,b,len);hend(&h,out);
}
static int write_summary(Job *j,const char *uuid,const Byte seal[32]){
    Byte b[80]={0};memcpy(b,"FSSUM02",8);pack64(b+8,j->s->logical_bytes);pack64(b+16,j->s->new_payload_bytes);
    pack64(b+24,j->s->entries);pack64(b+32,j->s->manifest_bytes);pack64(b+40,j->s->new_stored_bytes);summary_digest(uuid,seal,b,48,b+48);
    int fd=openat(j->stage,"summary",WF,0400);if(fd<0)return fail(j,errno);
    int ok=writen(fd,b,sizeof(b))&&durable(fd);if(close(fd))ok=0;return ok||fail(j,errno);
}
static int restore_capacity(Job *j,int v,int dst,const char *uuid){
    // Logical size alone badly underestimates a million tiny resources. Allow
    // a full target allocation unit of tail rounding + directory/inode overhead
    // per member. Old/missing summaries take a conservative format upper bound.
    uint64_t entries=j->s->manifest_bytes/74+1;
    Byte b[80],seal[32],hash[32];struct stat st;int fd=openat(v,"summary",RF);
    if(fd>=0){int ok=!fstat(fd,&st)&&S_ISREG(st.st_mode)&&(st.st_size==72||st.st_size==80)&&readn(fd,b,(size_t)st.st_size);
        close(fd);if(ok){size_t len=(size_t)st.st_size-32;fd=openat(v,"seal",RF);
            if(fd>=0){ok=readn(fd,seal,32);close(fd);}else ok=0;
            if(ok){summary_digest(uuid,seal,b,len,hash);
                uint64_t n=lo64(b+24);
                if(!memcmp(b,len==40?"FSSUM01":"FSSUM02",8)&&!memcmp(hash,b+len,32)&&lo64(b+8)==j->total&&
                    lo64(b+32)==j->s->manifest_bytes&&n&&n<=entries)entries=n;}
        }}
    struct statvfs fs;if(fstatvfs(dst,&fs))return fail(j,errno);
    uint64_t unit=(fs.f_frsize?fs.f_frsize:fs.f_bsize)+512;
    if(!unit||j->total>INT64_MAX||entries>((uint64_t)INT64_MAX-j->total)/unit)return fail(j,ENOSPC);
    return room(j,dst,j->total+entries*unit);
}
static int stage_begin(Job *j,const char *uuid){
    struct stat s;if(!fstatat(j->root,uuid,&s,AT_SYMLINK_NOFOLLOW))return fail(j,EEXIST);
    if(errno!=ENOENT)return fail(j,errno);
    int ok=room(j,j->root,4096);
    if(ok&&j->encode==1){
        struct statvfs fs;if(fstatvfs(j->root,&fs))ok=fail(j,errno);
        else{uint64_t u=fs.f_frsize?fs.f_frsize:fs.f_bsize;
            // Low actual volume headroom, or insufficient blocks for a fully
            // unique source plus reserve; speed mode (0) never gets promoted.
            if(u&&(fs.f_bavail<fs.f_blocks/10||(j->total+RESERVE+u-1)/u>fs.f_bavail))j->encode=2;
        }
    }
    if(ok&&(mkdirat(j->root,".stage",0700)||(j->stage=openat(j->root,".stage",DF))<0||
        (j->refs=mk(j->stage,"refs"))<0||(j->added=mk(j->stage,"added"))<0))ok=fail(j,errno);
    if(ok){int m=openat(j->stage,"manifest",WF,0600);ok=m<0?fail(j,errno):begin_stream(j,m,uuid);}
    return ok;
}
static int stage_commit(Job *j,const char *uuid,const char *last){
    struct stat s;int ok=running(j);
    if(ok&&j->s->logical_bytes!=j->total)ok=fail(j,ESTALE);
    if(ok){int f=fileno(j->mf);
        if(fflush(j->mf)||fchmod(f,0400)||!durable(f)||fstat(f,&s))ok=fail(j,errno);else j->s->manifest_bytes=(uint64_t)s.st_size;}
    if(ok){Byte seal[32];hend(&j->mh,seal);hex(seal,j->s->manifest_sha256);strcpy(j->s->app_name,last);
        int f=openat(j->stage,"seal",WF,0400);if(f<0)ok=fail(j,errno);
        else{ok=(writen(f,seal,32)&&durable(f))||fail(j,errno);close(f);if(ok)ok=write_summary(j,uuid,seal);}}
    for(int i=0;ok&&i<16;i++)if(j->dirty[i]&&fsync(j->shards[i]))ok=fail(j,errno);
    if(ok&&(fsync(j->objects)||fsync(j->refs)||fsync(j->added)||fsync(j->stage)))ok=fail(j,errno);
    close_stream(j);if(ok)ok=running(j);
    if(ok&&rename_excl(j->root,".stage",j->root,uuid))ok=fail(j,errno);
    if(ok&&fsync(j->root))ok=fail(j,errno);
    if(ok)(void)erase(j->stage,"added",0); // safe to leave after durable commit
    return ok;
}
static int capture_child(Job *j,int parent,char *last,const char *uuid){
    int app=openat(parent,last,DF);if(app<0)return fail(j,errno);
    int ok=estimate(j,app,&j->total,0);close(app);
    if(ok)ok=stage_begin(j,uuid);
    if(ok){int a=openat(j->stage,"source-audit",O_CREAT|O_EXCL|O_RDWR|O_CLOEXEC,0600);
        if(a<0)ok=fail(j,errno);
        else if(unlinkat(j->stage,"source-audit",0)||!(j->audit=fdopen(a,"w+b"))){close(a);ok=fail(j,errno);}}
    if(ok)ok=capture_node(j,parent,last,0)&&running(j);
    if(ok&&(fflush(j->audit)||fseeko(j->audit,0,SEEK_SET)))ok=fail(j,errno);
    if(ok)ok=audit_check(j,parent,fgetc(j->audit),0);
    if(j->audit){fclose(j->audit);j->audit=NULL;}
    return ok&&stage_commit(j,uuid,last);
}
static int capture(Job *j,const char *path,const char *uuid){
    if(!path||strlen(path)>=PATH_MAX)return fail(j,EINVAL);
    char p[PATH_MAX];strcpy(p,path);char *last=strrchr(p,'/');if(!last||last==p||!app_name(last+1))return fail(j,EINVAL);
    *last++=0;int parent=open(p,DF);if(parent<0)return fail(j,errno);
    int ok=capture_child(j,parent,last,uuid);close(parent);return ok;
}
static int one_version(Job *j,const char *uuid,const char *path,const char *expected){
    int v=openat(j->root,uuid,DF);if(v<0)return fail(j,errno);
    struct stat reserved={0};int recorded=0;
    int dst=-1,tmp=-1,created=0,ok=1;char name[64];snprintf(name,sizeof(name),".fs-restore-%s",uuid);
    if(j->op==FS_RESTORE){
        if(!path||(dst=open(path,DF))<0)ok=fail(j,errno);
        else if(mkdirat(dst,name,0700))ok=fail(j,errno);
        else{
            created=1;
            if(fstatat(dst,name,&reserved,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(reserved.st_mode))ok=fail(j,ESTALE);
            else{recorded=1;if((tmp=openat(dst,name,DF))<0)ok=fail(j,errno);}
        }}
    if(ok&&created){
        struct stat held;
        if(fstat(tmp,&held)||held.st_dev!=reserved.st_dev||held.st_ino!=reserved.st_ino)ok=fail(j,ESTALE);
    }
    if(ok)ok=replay(j,v,tmp,uuid);
    // replay verified the whole file/manifest stream and the store's seal.
    // Check a routing checkpoint before the new tree acquires its final name.
    if(ok&&expected&&strcmp(expected,j->s->manifest_sha256)){
        j->restore_check=FS_CHECK_GENERATION;ok=fail(j,ESTALE);
    }
    close_stream(j);close(v);
    int named=0;
    if(created&&tmp>=0){
        struct stat pinned,current;
        named=!fstat(tmp,&pinned)&&!fstatat(dst,name,&current,AT_SYMLINK_NOFOLLOW)&&
              S_ISDIR(current.st_mode)&&recorded&&pinned.st_dev==reserved.st_dev&&pinned.st_ino==reserved.st_ino&&
              pinned.st_dev==current.st_dev&&pinned.st_ino==current.st_ino;
        if(!named&&ok)ok=fail(j,ESTALE);
    }
    if(ok&&j->op==FS_RESTORE){
        /* Rename WITHIN one parent. Moving an already read-only 0555 app
           between directories can require write permission on the app's '..'
           entry. Never chmod the original or publish with the wrong mode. */
        ok=running(j)&&(!rename_excl(dst,name,dst,j->s->app_name)||fail(j,errno));
        if(ok)created=0; /* A new sibling appearing under 'name' is not ours. */
    }
    if(created&&named){
        /* Discard only our adopted temporary root. Its saved final mode may
           already be read-only if a seal, cancellation or no-clobber failed. */
        int clean=!fchmod(tmp,0700)&&erase(dst,name,0);
        if(!clean&&ok)ok=fail(j,errno?errno:EIO);
    }
    if(created&&tmp<0&&recorded){
        /* No payload was written if opening our new directory failed. Remove
           only that recorded empty directory, never recurse without a pin. */
        struct stat current;
        if(!fstatat(dst,name,&current,AT_SYMLINK_NOFOLLOW)&&S_ISDIR(current.st_mode)&&
           current.st_dev==reserved.st_dev&&current.st_ino==reserved.st_ino)(void)unlinkat(dst,name,AT_REMOVEDIR);
    }
    if(tmp>=0)close(tmp);
    if(dst>=0)close(dst);
    return ok;
}
#include "FSSnapshotGarbage.h"
static int store_open(const char *store,int create){
    if(create){
        if(mkdir(store,0700)&&errno!=EEXIST)return -1;
        // The root and newly-created Application Support entry must survive as
        // directory entries too. Do not descend through untrusted input paths.
        char p[PATH_MAX];if(strlen(store)>=sizeof(p)){errno=ENAMETOOLONG;return -1;}strcpy(p,store);
        for(int level=0;level<2;level++){char *slash=strrchr(p,'/');if(!slash||slash==p)break;*slash=0;
            int d=open(p,DF);if(d<0)return -1;int e=fsync(d)?errno:0;close(d);if(e){errno=e;return -1;}}
    }
    return open(store,DF);
}
static void cp_writer_recover(Job *j);
static Job *job_open(int root,int op,int allow_encode,const FSSnapshotSink *sink,int (*cancelled)(void *),
            void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    Job *j=calloc(1,sizeof(*j));if(!j){close(root);errno=ENOMEM;return NULL;}memset(j->shards,-1,sizeof(j->shards));
    j->s=s;j->root=root;j->stage=j->added=j->refs=j->objects=j->hints=-1;j->op=op;j->sink=sink;j->encode=allow_encode;j->cancel=cancelled;j->progress=progress;j->ctx=ctx;
    int writer=op==FS_CAPTURE||op==FS_DELETE||op==FS_GC,lock=(writer||op==GC_CHECKED)?LOCK_EX:LOCK_SH;
    while(running(j)&&flock(root,lock|LOCK_NB)){
        if(errno!=EWOULDBLOCK&&errno!=EAGAIN&&errno!=EINTR){fail(j,errno);break;}
        struct timespec delay={0,50000000};nanosleep(&delay,NULL);}
    if(!j->err){j->objects=writer?mk(root,"objects"):openat(root,"objects",DF);j->hints=writer?mk(root,"hints"):(op==GC_CHECKED||op==GC_PREVIEW)?openat(root,"hints",DF):-1;
        if(j->objects<0||((writer||op==GC_CHECKED||op==GC_PREVIEW)&&j->hints<0))fail(j,errno);}
    if(!j->err&&writer&&(!reap_stage(j)||!erase(root,".trash",0)))fail(j,errno);
    if(!j->err&&writer)cp_writer_recover(j);
    return j;
}
static int job_close(Job *j){
    close_stream(j);if(j->stage>=0)close(j->stage);
    if(j->added>=0)close(j->added);
    for(int i=0;i<16;i++)if(j->shards[i]>=0)close(j->shards[i]);
    if(j->objects>=0)close(j->objects);
    if(j->hints>=0)close(j->hints);
    close(j->root);int e=j->err;free(j);return e;
}
static int checked_garbage(int action,const char *store,int (*cancelled)(void *),void *ctx,uint64_t *count,uint64_t *allocated){
    if(!store||!count||!allocated)return EINVAL;
    *count=*allocated=0;if(cancelled&&cancelled(ctx))return ECANCELED;
    int root=store_open(store,0);if(root<0)return errno==ENOENT?0:errno;
    FSSnapshotStats scratch;Job *j=job_open(root,action,0,NULL,cancelled,NULL,ctx,&scratch);if(!j)return errno;
    uint64_t n=0,bytes=0;
    if(!j->err)gc_sweep(j,action==GC_CHECKED,&n,&bytes);
    int rc=job_close(j);if(!rc){*count=n;*allocated=bytes;}return rc;
}
int fs_snapshot_gc_preview(const char *store,int (*cancelled)(void *),void *ctx,uint64_t *count,uint64_t *allocated){
    return checked_garbage(GC_PREVIEW,store,cancelled,ctx,count,allocated);
}
int fs_snapshot_gc_collect(const char *store,int (*cancelled)(void *),void *ctx,uint64_t *count,uint64_t *allocated){
    return checked_garbage(GC_CHECKED,store,cancelled,ctx,count,allocated);
}
static int operate(int op,const char *store,const char *uuid,const char *path,const FSSnapshotSink *sink,int allow_encode,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s,
        const char *expected,int *check){
    if(!s||!store||op<FS_CAPTURE||op>FS_STREAM||(op!=FS_GC&&!uuid_ok(uuid)))return EINVAL;
    memset(s,0,sizeof(*s));int root=store_open(store,op==FS_CAPTURE);if(root<0)return errno;
    if(op==FS_EXISTS){struct stat st;int rc=fstatat(root,uuid,&st,AT_SYMLINK_NOFOLLOW)?errno:S_ISDIR(st.st_mode)?0:EBADMSG;close(root);return rc;}
    Job *j=job_open(root,op,allow_encode,sink,cancelled,progress,ctx,s);if(!j)return errno;
    if(!j->err)switch(op){
        case FS_CAPTURE:if(!capture(j,path,uuid))(void)reap_stage(j);break;
        case FS_RESTORE:case FS_VALIDATE:case FS_STREAM:one_version(j,uuid,path,expected);break;
        case FS_DELETE:if(renameat(root,uuid,root,".trash")||fsync(root)||!erase(root,".trash",0)){fail(j,errno);break;}sweep(j);break;
        case FS_GC:sweep(j);break;}
    if(check)*check=j->restore_check;
    return job_close(j);
}
int fs_snapshot(int op,const char *store,const char *uuid,const char *path,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    if(op==FS_STREAM)return EINVAL;
    return operate(op,store,uuid,path,NULL,1,cancelled,progress,ctx,s,NULL,NULL);
}
int fs_snapshot_restore_checked(const char *store,const char *uuid,const char *path,const char *expected,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s,int *check){
    Byte digest[32];if(!check)return EINVAL;
    *check=FS_CHECK_NONE;if(expected&&!unhex(expected,digest))return EINVAL;
    return operate(FS_RESTORE,store,uuid,path,NULL,1,cancelled,progress,ctx,s,expected,check);
}
int fs_snapshot_capture_policy(const char *store,const char *uuid,const char *path,int allow_encode,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    if(allow_encode<0||allow_encode>2)return EINVAL;
    return operate(FS_CAPTURE,store,uuid,path,NULL,allow_encode,cancelled,progress,ctx,s,NULL,NULL);
}
int fs_snapshot_stream(const char *store,const char *uuid,const FSSnapshotSink *sink,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    if(!sink||!sink->entry||!sink->bytes||!sink->end_file)return EINVAL;
    return operate(FS_STREAM,store,uuid,NULL,sink,0,cancelled,progress,ctx,s,NULL,NULL);
}

static int read_summary(int v,const char *uuid,FSSummaryVisit visit,void *ctx){
    Byte header[52],seal[32],summary[80],hash[32];struct stat st;
    int m=openat(v,"manifest",RF);if(m<0)return errno;
    int ok=!fstat(m,&st)&&S_ISREG(st.st_mode)&&readn(m,header,sizeof(header))&&!memcmp(header,"FSOBJ01",8)&&!memcmp(header+8,uuid,36);
    close(m);if(!ok)return EBADMSG;
    uint64_t logical=lo64(header+44),manifest=(uint64_t)st.st_size;if(logical>INT64_MAX)return EBADMSG;
    int s=openat(v,"seal",RF);if(s<0)return errno;
    ok=!fstat(s,&st)&&S_ISREG(st.st_mode)&&st.st_size==32&&readn(s,seal,32);close(s);if(!ok)return EBADMSG;
    int fd=openat(v,"summary",RF);if(fd<0)return errno==ENOENT?visit(ctx,uuid,logical,0,0,0):errno;
    ok=!fstat(fd,&st)&&S_ISREG(st.st_mode)&&(st.st_size==72||st.st_size==80)&&readn(fd,summary,(size_t)st.st_size);
    close(fd);if(!ok)return EBADMSG;
    size_t payload=(size_t)st.st_size-32;summary_digest(uuid,seal,summary,payload,hash);
    if(memcmp(summary,payload==40?"FSSUM01":"FSSUM02",8)||memcmp(hash,summary+payload,32)||lo64(summary+8)!=logical||lo64(summary+32)!=manifest)return EBADMSG;
    uint64_t added=lo64(summary+16),stored=payload==40?added:lo64(summary+40);
    return stored<=added?visit(ctx,uuid,logical,added,1,stored):EBADMSG;
}
int fs_snapshot_versions(const char *store,FSSummaryVisit visit,int (*cancelled)(void *),void *ctx){
    if(!store||!visit)return EINVAL;
    int root=open(store,DF);if(root<0)return errno==ENOENT?0:errno;
    int e=0;while(flock(root,LOCK_SH|LOCK_NB)){if(errno!=EWOULDBLOCK&&errno!=EAGAIN&&errno!=EINTR){e=errno;break;}
        if(cancelled&&cancelled(ctx)){e=ECANCELED;break;}struct timespec t={0,50000000};nanosleep(&t,NULL);}
    DIR *d=NULL;if(!e&&!(d=list(root)))e=errno;
    while(!e){if(cancelled&&cancelled(ctx)){e=ECANCELED;break;}
        struct dirent *v=next_entry(d);if(!v){e=errno;break;}if(!uuid_ok(v->d_name))continue;
        int f=openat(root,v->d_name,DF);if(f<0){e=errno;break;}e=read_summary(f,v->d_name,visit,ctx);close(f);}
    if(d)closedir(d);
    close(root);return e;
}
