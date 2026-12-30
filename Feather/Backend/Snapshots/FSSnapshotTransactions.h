// Store-wide flock: concurrent shared readers; exclusive transaction/GC. A
// committed immutable manifest owns exactly one reference link per used extent.
static int begin_stream(Job *j,int fd,const char *uuid){
    j->mf=fdopen(fd,j->op==FS_CAPTURE?"wb":"rb");if(!j->mf){close(fd);return fail(j,errno);}
    hinit(&j->mh);char magic[8]="FSOBJ01",id[37]={0};memcpy(id,uuid,36);
    if(!raw(j,magic,8)||memcmp(magic,"FSOBJ01",8)||!raw(j,id,36)||memcmp(id,uuid,36)||!u64(j,&j->total)||j->total>INT64_MAX)return fail(j,EBADMSG);
    return 1;
}
static void close_stream(Job *j){if(j->mf){fclose(j->mf);j->mf=NULL;}if(j->refs>=0){close(j->refs);j->refs=-1;}}
static int replay(Job *j,int dir,int dst,const char *uuid){
    if((j->refs=openat(dir,"refs",DF))<0)return fail(j,errno);
    int m=openat(dir,"manifest",RF);if(m<0)return fail(j,errno);
    struct stat s;if(fstat(m,&s)||!S_ISREG(s.st_mode)||s.st_size<52){close(m);return fail(j,EBADMSG);}
    j->s->manifest_bytes=(uint64_t)s.st_size;
    char type=0;if(!begin_stream(j,m,uuid)||(j->op==FS_RESTORE&&!room(j,dst,j->total))||
        !raw(j,&type,1)||!replay_node(j,dst,type,0))return 0;
    Byte got[32],expected[32];hend(&j->mh,got);
    if(fgetc(j->mf)!=EOF||ferror(j->mf)||j->s->logical_bytes!=j->total)return fail(j,EBADMSG);
    int f=openat(dir,"seal",RF);if(f<0)return fail(j,errno);
    int ok=!fstat(f,&s)&&S_ISREG(s.st_mode)&&s.st_size==32&&readn(f,expected,32)&&!memcmp(got,expected,32);close(f);
    if(ok)hex(got,j->s->manifest_sha256);
    return ok||fail(j,EBADMSG);
}
static int reap_stage(Job *j){
    int stage=openat(j->root,".stage",DF);if(stage<0)return errno==ENOENT;
    int a=openat(stage,"added",DF),ok=1;
    if(a<0){ok=errno==ENOENT;}else{
        DIR *d=list(a);if(!d)ok=0;
        while(ok){struct dirent *v=next_entry(d);if(!v){ok=!errno;break;}
            Byte key[32];struct stat x,y;if(!unhex(v->d_name,key)||fstatat(a,v->d_name,&x,AT_SYMLINK_NOFOLLOW)){ok=0;break;}
            int dir=shard(j,key,0);if(dir<0||fstatat(dir,v->d_name,&y,AT_SYMLINK_NOFOLLOW)){if(errno!=ENOENT)ok=0;continue;}
            // Only our never-published, inode-matched first installation. At
            // most catalog + uncommitted ref + this rollback ledger can own it.
            if(y.st_dev==x.st_dev&&y.st_ino==x.st_ino&&y.st_nlink<=3&&unlinkat(dir,v->d_name,0))ok=0;
        }if(d)closedir(d);close(a);
    }close(stage);return ok&&erase(j->root,".stage",0);
}
static int capture(Job *j,const char *path,const char *uuid){
    if(!path||strlen(path)>=PATH_MAX)return fail(j,EINVAL);
    char p[PATH_MAX];strcpy(p,path);char *last=strrchr(p,'/');if(!last||last==p||!app_name(last+1))return fail(j,EINVAL);
    *last++=0;int parent=open(p,DF);if(parent<0)return fail(j,errno);
    struct stat s;if(!fstatat(j->root,uuid,&s,AT_SYMLINK_NOFOLLOW)||errno!=ENOENT){close(parent);return fail(j,EEXIST);}
    int app=openat(parent,last,DF);if(app<0){close(parent);return fail(j,errno);}
    int ok=estimate(j,app,&j->total,0)&&room(j,j->root,4096);close(app);
    if(ok&&(mkdirat(j->root,".stage",0700)||(j->stage=openat(j->root,".stage",DF))<0||
        (j->refs=mk(j->stage,"refs"))<0||(j->added=mk(j->stage,"added"))<0))ok=fail(j,errno);
    if(ok){int m=openat(j->stage,"manifest",WF,0600);ok=m<0?fail(j,errno):begin_stream(j,m,uuid);}
    if(ok)ok=capture_node(j,parent,last,0)&&running(j);
    close(parent);
    if(ok&&j->s->logical_bytes!=j->total)ok=fail(j,ESTALE);
    if(ok){int f=fileno(j->mf);
        if(fflush(j->mf)||fchmod(f,0400)||!durable(f)||fstat(f,&s))ok=fail(j,errno);else j->s->manifest_bytes=(uint64_t)s.st_size;}
    if(ok){Byte seal[32];hend(&j->mh,seal);hex(seal,j->s->manifest_sha256);strcpy(j->s->app_name,last);
        int f=openat(j->stage,"seal",WF,0400);if(f<0)ok=fail(j,errno);
        else{ok=(writen(f,seal,32)&&durable(f))||fail(j,errno);close(f);}}
    for(int i=0;ok&&i<16;i++)if(j->dirty[i]&&fsync(j->shards[i]))ok=fail(j,errno);
    if(ok&&(fsync(j->objects)||fsync(j->refs)||fsync(j->added)||fsync(j->stage)))ok=fail(j,errno);
    close_stream(j);if(ok)ok=running(j);
    if(ok&&rename_excl(j->root,".stage",j->root,uuid))ok=fail(j,errno);
    if(ok&&fsync(j->root))ok=fail(j,errno);
    if(ok)(void)erase(j->stage,"added",0); // safe to leave after durable commit
    return ok;
}
static int one_version(Job *j,const char *uuid,const char *path){
    int v=openat(j->root,uuid,DF);if(v<0)return fail(j,errno);
    int dst=-1,tmp=-1,created=0,ok=1;char name[64];snprintf(name,sizeof(name),".fs-restore-%s",uuid);
    if(j->op==FS_RESTORE){
        if(!path||(dst=open(path,DF))<0)ok=fail(j,errno);
        else if(mkdirat(dst,name,0700))ok=fail(j,errno);
        else{created=1;if((tmp=openat(dst,name,DF))<0)ok=fail(j,errno);}}
    if(ok)ok=replay(j,v,tmp,uuid);
    close_stream(j);close(v);
    if(ok&&j->op==FS_RESTORE)ok=running(j)&&(!rename_excl(tmp,j->s->app_name,dst,j->s->app_name)||fail(j,errno));
    if(tmp>=0)close(tmp);
    if(created&&!erase(dst,name,0)&&ok)ok=fail(j,errno);
    if(dst>=0)close(dst);
    return ok;
}
static int sweep(Job *j){
    // Validate every live manifest and all its reference links before sweep.
    // Never infer unreachability from an unreadable or damaged manifest.
    int op=j->op;j->op=FS_GC;DIR *d=list(j->root);if(!d)return fail(j,errno);
    int ok=1;while(ok&&running(j)){struct dirent *v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}
        if(!uuid_ok(v->d_name))continue;
        memset(j->s,0,sizeof(*j->s));ok=one_version(j,v->d_name,NULL);}
    closedir(d);
    for(int i=0;ok&&running(j)&&i<16;i++){char sub[3];snprintf(sub,sizeof(sub),"%02x",i);int dir=openat(j->objects,sub,DF);
        if(dir<0){if(errno==ENOENT)continue;ok=fail(j,errno);break;}
        d=list(dir);if(!d)ok=fail(j,errno);
        while(ok&&running(j)){struct dirent *v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}Byte key[32];struct stat s;
            if(!unhex(v->d_name,key)||fstatat(dir,v->d_name,&s,AT_SYMLINK_NOFOLLOW)||!S_ISREG(s.st_mode))ok=fail(j,EBADMSG);
            else if(s.st_nlink==1&&unlinkat(dir,v->d_name,0))ok=fail(j,errno);}
        if(d)closedir(d);
        close(dir);}
    if(ok&&running(j)){d=list(j->hints);if(!d)ok=fail(j,errno);
        while(ok&&running(j)){struct dirent *v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}
            char n[66]={0};Byte key[32];struct stat s;ssize_t k=readlinkat(j->hints,v->d_name,n,65);int stale=k!=64||!unhex(n,key);
            if(!stale){int dir=shard(j,key,0);if(dir<0||fstatat(dir,n,&s,AT_SYMLINK_NOFOLLOW)){
                if(errno!=ENOENT){ok=fail(j,errno);break;}stale=1;}}
            if(stale&&unlinkat(j->hints,v->d_name,0))ok=fail(j,errno);
        }if(d)closedir(d);}
    j->op=op;return ok&&!j->err;
}
static int operate(int op,const char *store,const char *uuid,const char *path,const FSSnapshotSink *sink,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    if(!s||!store||op<FS_CAPTURE||op>FS_STREAM||(op!=FS_GC&&!uuid_ok(uuid)))return EINVAL;
    memset(s,0,sizeof(*s));if(op==FS_CAPTURE&&mkdir(store,0700)&&errno!=EEXIST)return errno;
    int root=open(store,DF);if(root<0)return errno;
    if(op==FS_EXISTS){struct stat st;int rc=fstatat(root,uuid,&st,AT_SYMLINK_NOFOLLOW)?errno:S_ISDIR(st.st_mode)?0:EBADMSG;close(root);return rc;}
    Job *j=calloc(1,sizeof(*j));if(!j){close(root);return ENOMEM;}memset(j->shards,-1,sizeof(j->shards));
    j->s=s;j->root=root;j->stage=j->added=j->refs=j->objects=j->hints=-1;j->op=op;j->sink=sink;j->cancel=cancelled;j->progress=progress;j->ctx=ctx;
    int writer=op==FS_CAPTURE||op==FS_DELETE||op==FS_GC,lock=writer?LOCK_EX:LOCK_SH;
    while(running(j)&&flock(root,lock|LOCK_NB)){
        if(errno!=EWOULDBLOCK&&errno!=EAGAIN&&errno!=EINTR){fail(j,errno);break;}
        struct timespec delay={0,50000000};nanosleep(&delay,NULL);}
    if(!j->err){j->objects=writer?mk(root,"objects"):openat(root,"objects",DF);j->hints=writer?mk(root,"hints"):-1;
        if(j->objects<0||(writer&&j->hints<0))fail(j,errno);}
    if(!j->err&&writer&&(!reap_stage(j)||!erase(root,".trash",0)))fail(j,errno);
    if(!j->err)switch(op){
        case FS_CAPTURE:if(!capture(j,path,uuid))(void)reap_stage(j);break;
        case FS_RESTORE:case FS_VALIDATE:case FS_STREAM:one_version(j,uuid,path);break;
        case FS_DELETE:if(renameat(root,uuid,root,".trash")||fsync(root)||!erase(root,".trash",0)){fail(j,errno);break;}sweep(j);break;
        case FS_GC:sweep(j);break;}
    close_stream(j);if(j->stage>=0)close(j->stage);
    if(j->added>=0)close(j->added);
    for(int i=0;i<16;i++)if(j->shards[i]>=0)close(j->shards[i]);
    if(j->objects>=0)close(j->objects);
    if(j->hints>=0)close(j->hints);
    close(root);int e=j->err;free(j);return e;
}
int fs_snapshot(int op,const char *store,const char *uuid,const char *path,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    if(op==FS_STREAM)return EINVAL;
    return operate(op,store,uuid,path,NULL,cancelled,progress,ctx,s);
}
int fs_snapshot_stream(const char *store,const char *uuid,const FSSnapshotSink *sink,
        int (*cancelled)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx,FSSnapshotStats *s){
    if(!sink||!sink->entry||!sink->bytes||!sink->end_file)return EINVAL;
    return operate(FS_STREAM,store,uuid,NULL,sink,cancelled,progress,ctx,s);
}
