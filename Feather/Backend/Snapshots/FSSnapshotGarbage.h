// All calls hold the store flock. Preview and user-initiated collection are
// deliberately NOT recovery writers: merely inspecting never reaps a stage.
enum { GC_CHECKED= -11, GC_PREVIEW= -12 };

static int gc_directory(Job *j,int fd,dev_t dev){
    struct stat st;if(fstat(fd,&st))return fail(j,errno);
    return (S_ISDIR(st.st_mode)&&st.st_uid==geteuid()&&st.st_dev==dev&&(st.st_mode&07777)==0700)||fail(j,EBADMSG);
}
static int gc_versions(Job *j,int skip_leased_stage){
    DIR *d=list(j->root);if(!d)return fail(j,errno);
    int ok=1;while(ok&&running(j)){
        struct dirent *v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}
        const char *n=v->d_name;
        if(!strcmp(n,"objects")||!strcmp(n,"hints"))continue;
        // A checkpoint pins only canonical inodes. Like an external hard link
        // it cannot make an object single-link/reclaimable. Never sweep inside.
        if(!strcmp(n,".resume-v1")||!strcmp(n,".resume-build-v1")){
            int f=openat(j->root,n,DF);if(f<0){ok=fail(j,errno);break;}
            struct stat st;ok=!fstat(j->root,&st)&&gc_directory(j,f,st.st_dev);close(f);if(!ok)fail(j,EBADMSG);continue;
        }
        if(skip_leased_stage&&!strcmp(n,".stage"))continue;
        if(!strcmp(n,".stage")||!strcmp(n,".trash")){ok=fail(j,EBUSY);break;}
        if(!uuid_ok(n)){ok=fail(j,EBADMSG);break;}
        memset(j->s,0,sizeof(*j->s));ok=one_version(j,n,NULL,NULL);
    }
    closedir(d);return ok&&!j->err;
}
static int gc_one(Job *j,int dir,int idx,dev_t dev,const char *n,int apply,uint64_t *count,uint64_t *bytes){
    Byte key[32];struct stat st,now;
    if(!unhex(n,key)||(key[0]>>4)!=idx)return fail(j,EBADMSG);
    if(fstatat(dir,n,&st,AT_SYMLINK_NOFOLLOW))return fail(j,errno);
    if(!S_ISREG(st.st_mode)||(st.st_mode&07777)!=0400||st.st_uid!=geteuid()||
       st.st_dev!=dev||st.st_size<=0||st.st_size>BLOCK||st.st_nlink<1)return fail(j,EBADMSG);
    // An extra hard link is a reason to retain, never evidence of reclaimability.
    if(st.st_nlink!=1)return 1;
    int fd=openat(dir,n,RF);if(fd<0)return fail(j,errno);
    Meta m={0};int ok=!fstat(fd,&now)&&same_marker(st,now)&&now.st_nlink==1&&metadata(j,fd,dir,n,now,&m);
    // For an orphan do not trust the name, codec envelope, mode or samples.
    // Bypass the one-block cache; bind the actual read inode to the name again.
    size_t len=0;j->base_cache.n=0;
    if(ok)ok=load_obj(j,key,j->base,&len)&&same_marker(j->base_cache.marker,st)&&
        !fstatat(dir,n,&now,AT_SYMLINK_NOFOLLOW)&&same_marker(now,st)&&now.st_nlink==1;
    if(!ok){close(fd);return fail(j,EBADMSG);}
    if(st.st_blocks<0||(uint64_t)st.st_blocks>(UINT64_MAX-*bytes)/512||*count==UINT64_MAX){close(fd);return fail(j,EOVERFLOW);}
    if(apply&&unlinkat(dir,n,0)){int e=errno;close(fd);return fail(j,e);}
    close(fd);(*count)++;*bytes+=(uint64_t)st.st_blocks*512;return 1;
}
static int gc_objects(Job *j,dev_t dev,int apply,uint64_t *count,uint64_t *bytes){
    DIR *top=list(j->objects);if(!top)return fail(j,errno);
    int ok=1;while(ok&&running(j)){
        struct dirent *v=next_entry(top);if(!v){if(errno)ok=fail(j,errno);break;}
        const char *n=v->d_name;
        if(strlen(n)!=2||n[0]!='0'||!hexchar(n[1])){ok=fail(j,EBADMSG);break;}
        int idx=n[1]<='9'?n[1]-'0':n[1]-'a'+10;
        int dir=openat(j->objects,n,DF);if(dir<0){ok=fail(j,errno);break;}
        ok=gc_directory(j,dir,dev);DIR *d=ok?list(dir):NULL;if(!d)ok=fail(j,errno);
        uint64_t start=*count;
        while(ok&&running(j)){
            v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}
            ok=gc_one(j,dir,idx,dev,v->d_name,apply,count,bytes);
        }
        if(d)closedir(d);
        if(apply&&*count!=start&&fsync(dir))ok=fail(j,errno);
        close(dir);
    }
    closedir(top);return ok&&!j->err;
}
static int gc_hints(Job *j,int apply){
    DIR *d=list(j->hints);if(!d)return fail(j,errno);
    int ok=1,removed=0;while(ok&&running(j)){
        struct dirent *v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}
        char n[66]={0};Byte key[32];struct stat s;
        if(!unhex(v->d_name,key)||fstatat(j->hints,v->d_name,&s,AT_SYMLINK_NOFOLLOW)||
           !S_ISLNK(s.st_mode)||s.st_nlink!=1||s.st_uid!=geteuid()||
           readlinkat(j->hints,v->d_name,n,65)!=64||!unhex(n,key)){ok=fail(j,EBADMSG);break;}
        if(!apply)continue;
        int dir=shard(j,key,0);
        if(dir<0||fstatat(dir,n,&s,AT_SYMLINK_NOFOLLOW)){
            if(errno!=ENOENT||unlinkat(j->hints,v->d_name,0)){ok=fail(j,errno);break;}
            removed=1;
        }
    }
    closedir(d);if(removed&&fsync(j->hints))ok=fail(j,errno);
    return ok&&!j->err;
}
static int gc_sweep(Job *j,int apply,uint64_t *count,uint64_t *bytes){
    struct stat s;if(fstat(j->root,&s))return fail(j,errno);
    int op=j->op;j->op=FS_GC;
    int ok=gc_directory(j,j->root,s.st_dev)&&gc_directory(j,j->objects,s.st_dev)&&gc_directory(j,j->hints,s.st_dev)&&
        gc_versions(j,0)&&gc_hints(j,0)&&gc_objects(j,s.st_dev,0,count,bytes);
    // Full-store preflight completed with ZERO unlinks. Rewalk while holding
    // the same exclusive lease and recheck every actual candidate immediately
    // before unlinking. This uses bounded RAM and needs no scratch disk.
    if(ok&&apply){uint64_t n=0,b=0;ok=gc_objects(j,s.st_dev,1,&n,&b)&&gc_hints(j,1);
        if(ok&&(n!=*count||b!=*bytes))ok=fail(j,ESTALE);}
    j->op=op;return ok&&!j->err;
}
static int sweep(Job *j){uint64_t n=0,b=0;return gc_sweep(j,1,&n,&b);}
