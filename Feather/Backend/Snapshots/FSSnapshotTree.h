// Tree serialization. Reject rather than discard metadata outside this format.
typedef struct {uint64_t mode,uid,gid,sec,ns,bsec,bns,protection;} Meta;
static int metadata(Job *j,int fd,int parent,const char *name,struct stat s,Meta *m){
    m->mode=s.st_mode&07777;m->uid=s.st_uid;m->gid=s.st_gid;m->sec=(uint64_t)MT(s).tv_sec;m->ns=(uint64_t)MT(s).tv_nsec;
    if(s.st_uid!=geteuid()||s.st_gid!=getegid()||(!S_ISDIR(s.st_mode)&&s.st_nlink!=1))return fail(j,ENOTSUP);
#ifdef __APPLE__
    (void)parent;(void)name;
    if(fd<0||s.st_flags||flistxattr(fd,NULL,0,0)!=0)return fail(j,ENOTSUP);
    struct attrlist l={.bitmapcount=ATTR_BIT_MAP_COUNT,.commonattr=ATTR_CMN_EXTENDED_SECURITY};
    struct {uint32_t size;attrreference_t acl;Byte data[1024];} a={0};
    if(fgetattrlist(fd,&l,&a,sizeof(a),FSOPT_REPORT_FULLSIZE)||a.size>sizeof(a)||a.acl.attr_length)return fail(j,ENOTSUP);
    m->bsec=(uint64_t)s.st_birthtimespec.tv_sec;m->bns=(uint64_t)s.st_birthtimespec.tv_nsec;
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR && !TARGET_OS_MACCATALYST
    if(!S_ISLNK(s.st_mode)){int c=fcntl(fd,F_GETPROTECTIONCLASS);if(c<0)return fail(j,errno);m->protection=(unsigned)c;}
#endif
#else
    ssize_t n;if(S_ISLNK(s.st_mode)){char p[512];int k=snprintf(p,sizeof(p),"/proc/self/fd/%d/%s",parent,name);
        if(k<0||(size_t)k>=sizeof(p))return fail(j,ENAMETOOLONG);
        n=llistxattr(p,NULL,0);
    }else n=flistxattr(fd,NULL,0);
    if(n!=0)return fail(j,ENOTSUP); // includes extended ACLs
#endif
    return 1;
}
static int meta_io(Job *j,Meta *m){
    return u64(j,&m->mode)&&u64(j,&m->uid)&&u64(j,&m->gid)&&u64(j,&m->sec)&&u64(j,&m->ns)&&u64(j,&m->bsec)&&
        u64(j,&m->bns)&&u64(j,&m->protection)&&((m->mode<=07777&&m->uid==geteuid()&&m->gid==getegid()&&
        m->ns<1000000000&&m->bns<1000000000)||fail(j,EBADMSG));
}
static int set_meta(Job *j,int fd,int parent,const char *name,char type,Meta *m){
    struct timespec t[2]={{.tv_nsec=UTIME_OMIT},{.tv_sec=(time_t)m->sec,.tv_nsec=(long)m->ns}};
    if(type=='L'){
#ifdef __APPLE__
        struct stat st;if(fstat(fd,&st)||((st.st_mode&07777)!=m->mode&&fchmodat(parent,name,(mode_t)m->mode,AT_SYMLINK_NOFOLLOW)))return fail(j,errno);
#endif
        if(utimensat(parent,name,t,AT_SYMLINK_NOFOLLOW))return fail(j,errno);
    }else if(fchmod(fd,(mode_t)m->mode)||futimens(fd,t))return fail(j,errno);
#ifdef __APPLE__
    struct attrlist l={.bitmapcount=ATTR_BIT_MAP_COUNT,.commonattr=ATTR_CMN_CRTIME};
    struct timespec birth={.tv_sec=(time_t)m->bsec,.tv_nsec=(long)m->bns};
    if(fsetattrlist(fd,&l,&birth,sizeof(birth),0))return fail(j,errno);
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR && !TARGET_OS_MACCATALYST
    if(type!='L'&&fcntl(fd,F_GETPROTECTIONCLASS)!=(int)m->protection&&fcntl(fd,F_SETPROTECTIONCLASS,(int)m->protection))return fail(j,errno);
#endif
#endif
    struct stat s;Meta actual={0};return (!fstatat(parent,name,&s,AT_SYMLINK_NOFOLLOW)&&metadata(j,fd,parent,name,s,&actual)&&
        !memcmp(&actual,m,sizeof(actual)))||fail(j,ENOTSUP);
}
static int estimate(Job *j,int fd,uint64_t *bytes,unsigned depth){
    if(depth>DEPTH)return fail(j,ELOOP);
    DIR *d=list(fd);if(!d)return fail(j,errno);
    int ok=1;while(ok&&running(j)){struct dirent *v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}
        struct stat s;if(fstatat(fd,v->d_name,&s,AT_SYMLINK_NOFOLLOW)){ok=fail(j,errno);break;}
        if(S_ISDIR(s.st_mode)){int sub=openat(fd,v->d_name,DF);if(sub<0){ok=fail(j,errno);break;}
            ok=estimate(j,sub,bytes,depth+1);close(sub);}
        else if(S_ISREG(s.st_mode)){if(s.st_size<0||*bytes>(uint64_t)INT64_MAX-(uint64_t)s.st_size)ok=fail(j,EOVERFLOW);
            else *bytes+=(uint64_t)s.st_size;}
        else if(!S_ISLNK(s.st_mode))ok=fail(j,ENOTSUP);
    }closedir(d);return ok&&!j->err;
}
// Source must be owned and quiescent. Recheck all already-read members just
// before commit, not just the file open at the time a mutation happens. This
// is an unlinked, operation-local identity journal, never resident library data.
static int audit_note(Job *j,char type,const char *name,const struct stat *s){
    Byte n=(Byte)strlen(name);
    return (fputc(type,j->audit)!=EOF&&fputc(n,j->audit)!=EOF&&fwrite(name,1,n,j->audit)==n&&
            fwrite(s,sizeof(*s),1,j->audit)==1)||fail(j,errno);
}
static int audit_check(Job *j,int parent,int type,int depth){
    if(!running(j))return 0;
    if(depth>DEPTH||!(type=='D'||type=='F'||type=='L'))return fail(j,EBADMSG);
    int n=fgetc(j->audit);char name[256];struct stat before,now;
    if(n<=0||fread(name,1,(size_t)n,j->audit)!=(size_t)n||fread(&before,sizeof(before),1,j->audit)!=1)return fail(j,EIO);
    name[n]=0;if(!component(name)||fstatat(parent,name,&now,AT_SYMLINK_NOFOLLOW)||!same_marker(before,now))return fail(j,ESTALE);
    if(type=='D'){int d=openat(parent,name,DF);if(d<0)return fail(j,errno);
        int ok=1,c;while((c=fgetc(j->audit))!='E'){if(!(ok=audit_check(j,d,c,depth+1)))break;}close(d);
        if(!ok)return 0;}
    return 1;
}
#ifdef __APPLE__
static int probe_metadata(Job *j,char type,Meta *m){
    // Verify exact birthtime, link handling, protection-class support and
    // inherited ACL/xattr behavior on the actual private volume before commit.
    const char *n="metadata-probe";int fd=-1;
    if(type=='D'){if(!mkdirat(j->stage,n,0700))fd=openat(j->stage,n,DF);}
    else if(type=='F')fd=openat(j->stage,n,WF,0600);
    else if(!symlinkat("not-followed",j->stage,n))fd=openat(j->stage,n,O_SYMLINK|O_CLOEXEC);
    if(fd<0)return fail(j,errno);
    int ok=set_meta(j,fd,j->stage,n,type,m);close(fd);
    if(unlinkat(j->stage,n,type=='D'?AT_REMOVEDIR:0))ok=fail(j,errno);
    return ok;
}
#endif
// save_block computed the digest over the original source (not an overlay
// key). For a nonempty one-block file these are exactly the same SHA input.
static void capture_file_digest(Job *j,uint64_t size,Hash *h,Byte out[32]){
    if(size&&size<=BLOCK)memcpy(out,j->written_block_sha,32);
    else hend(h,out);
}
static int capture_node(Job *j,int parent,char *name,int depth){
    if(depth>DEPTH||!component(name))return fail(j,EINVAL);
    if(!running(j))return 0;
    struct stat s,after;if(fstatat(parent,name,&s,AT_SYMLINK_NOFOLLOW))return fail(j,errno);
    char type=S_ISREG(s.st_mode)?'F':S_ISDIR(s.st_mode)?'D':S_ISLNK(s.st_mode)?'L':0;
    if(!type||(!depth&&type!='D'))return fail(j,ENOTSUP);
    int fd=-1;if(type!='L')fd=openat(parent,name,type=='D'?DF:RF);
#ifdef __APPLE__
    else fd=openat(parent,name,O_SYMLINK|O_CLOEXEC);
    if(fd<0)return fail(j,errno);
#endif
    if(type!='L'&&fd<0)return fail(j,errno);
    int ok=1;if(fd>=0&&(fstat(fd,&after)||!same_marker(s,after)))ok=fail(j,ESTALE);
    Meta m={0};if(ok)ok=metadata(j,fd,parent,name,s,&m)&&raw(j,&type,1)&&word(j,name,256)&&meta_io(j,&m);
    if(ok)ok=audit_note(j,type,name,&s);
#ifdef __APPLE__
    if(ok)ok=probe_metadata(j,type,&m);
#endif
    j->s->entries++;
    if(ok&&type=='F'){
        uint64_t size=(uint64_t)s.st_size,n=size;Hash h;hinit(&h);ok=u64(j,&n);
        while(ok&&n&&running(j)){size_t k=n>BLOCK?BLOCK:(size_t)n;
            if(!readn(fd,j->original,k)){ok=fail(j,errno);break;}
            if(size>BLOCK)hadd(&h,j->original,k);
            ok=save_block(j,k,size>BLOCK&&n==size?&h:NULL)&&report(j,k);n-=k;}
        if(ok){Byte file[32];capture_file_digest(j,size,&h,file);ok=raw(j,file,32);}
    }else if(ok&&type=='D'){
        DIR *d=list(fd);if(!d)ok=fail(j,errno);
        while(ok&&running(j)){struct dirent *v=next_entry(d);if(!v){if(errno)ok=fail(j,errno);break;}
            ok=capture_node(j,fd,v->d_name,depth+1);}
        if(d)closedir(d);
        char end='E';if(ok)ok=raw(j,&end,1)&&(fputc(end,j->audit)!=EOF||fail(j,errno));
    }else if(ok){char target[PATH_MAX+1];ssize_t k=readlinkat(parent,name,target,PATH_MAX);
        if(k<=0||k>=PATH_MAX)ok=fail(j,ENOTSUP);
        else{target[k]=0;ok=safe_target(target)?word(j,target,sizeof(target)):fail(j,ENOTSUP);}
    }
    if(ok&&(fstatat(parent,name,&after,AT_SYMLINK_NOFOLLOW)||!same_marker(s,after)))ok=fail(j,ESTALE);
    if(fd>=0)close(fd);
    return ok&&!j->err;
}
static int emit(Job *j,char type,Meta *m,uint64_t size,const char *link){
    if(!j->sink)return 1;
    int rc=j->sink->entry(j->ctx,j->path,type,(uint32_t)m->mode,(int64_t)m->sec,size,link);return !rc||fail(j,rc);
}
static int replay_file(Job *j,int fd,Meta *m){
    off_t off=0;if(j->catalog_add){off=ftello(j->mf);if(off<0)return fail(j,errno);hinit(&j->body_hash);j->hashing_body=1;}
    uint64_t n=0;if(!u64(j,&n)||n>j->total-j->s->logical_bytes)return fail(j,EBADMSG);
    uint64_t size=n;if(!emit(j,'F',m,n,NULL))return 0;
    Hash h;hinit(&h);const Byte *whole_sha=NULL;
    while(n){size_t k=n>BLOCK?BLOCK:(size_t)n;
        if(!running(j)||!restore_block(j,k,size<=BLOCK?&whole_sha:NULL))return 0;
        if(j->op!=FS_GC&&!whole_sha)hadd(&h,j->original,k);
        if(j->sink){int rc=j->sink->bytes(j->ctx,j->original,k);if(rc)return fail(j,rc);}
        if(fd>=0&&!writen(fd,j->original,k))return fail(j,errno);
        if(!report(j,k))return 0;
        n-=k;}
    Byte expected[32],real[32];if(!whole_sha){hend(&h,real);whole_sha=real;}
    if(!raw(j,expected,32))return 0;
    if(j->op!=FS_GC&&memcmp(whole_sha,expected,32))return bad(j,FS_CHECK_FILE);
    if(j->catalog_add){Byte h[32];hend(&j->body_hash,h);j->hashing_body=0;
        int e=j->catalog_add(j->catalog_ctx,j->path,'F',m->mode,(int64_t)m->sec,size,NULL,(uint64_t)off,h);
        if(e)return fail(j,e);}
    if(j->sink){int rc=j->sink->end_file(j->ctx);if(rc)return fail(j,rc);}
    return 1;
}
static int replay_node(Job *j,int parent,char type,int depth){
    if(depth>DEPTH||(!depth&&type!='D')||!(type=='D'||type=='F'||type=='L'))return fail(j,EBADMSG);
    if(!running(j))return 0;
    char name[256];Meta m={0};if(!word(j,name,sizeof(name))||!component(name)||!meta_io(j,&m))return fail(j,EBADMSG);
    if(!depth){if(!app_name(name))return fail(j,EBADMSG);strcpy(j->s->app_name,name);}
    j->s->entries++;size_t old=j->path_len;
    if(j->sink||j->catalog_add){size_t n=strlen(name);if(old+1+n>=sizeof(j->path))return fail(j,ENAMETOOLONG);
        if(old)j->path[j->path_len++]='/';
        memcpy(j->path+j->path_len,name,n+1);j->path_len+=n;}
    int restore=j->op==FS_RESTORE,fd=-1,ok=1;
    if(type=='D'){
        if(!emit(j,type,&m,0,NULL))return 0;
        if(depth&&j->catalog_add){int e=j->catalog_add(j->catalog_ctx,j->path,type,m.mode,(int64_t)m.sec,0,NULL,0,NULL);if(e)return fail(j,e);}
        if(restore){
            /* one_version created and pinned a private provisional top-level
               directory in the final parent. Restore the ROOT into that fd;
               its recorded manifest name/mode never change. Nested paths
               still use ordinary checked mkdir/open relative to their parent. */
            if(!depth){if((fd=dup(parent))<0)return fail(j,errno);}
            else if(mkdirat(parent,name,0700)||(fd=openat(parent,name,DF))<0)return fail(j,errno);
        }
        while(ok){char sub;if(!raw(j,&sub,1)){ok=0;break;}if(sub=='E')break;ok=replay_node(j,fd,sub,depth+1);}
    }else if(type=='F'){
        if(restore&&(fd=openat(parent,name,WF,0600))<0)return fail(j,errno);
        ok=replay_file(j,fd,&m);
    }else{char link[PATH_MAX+1];if(!word(j,link,sizeof(link))||!safe_target(link))ok=fail(j,EBADMSG);
        if(ok)ok=emit(j,type,&m,strlen(link),link);
        if(ok&&j->catalog_add){int e=j->catalog_add(j->catalog_ctx,j->path,type,m.mode,(int64_t)m.sec,strlen(link),link,0,NULL);if(e)ok=fail(j,e);}
        if(ok&&restore&&symlinkat(link,parent,name))ok=fail(j,errno);
#ifdef __APPLE__
        if(ok&&restore&&(fd=openat(parent,name,O_SYMLINK|O_CLOEXEC))<0)ok=fail(j,errno);
#endif
    }
    if(ok&&restore)ok=set_meta(j,fd,parent,depth?name:".",type,&m);
    if(fd>=0&&close(fd)&&ok)ok=fail(j,errno);
    j->path_len=old;j->path[old]=0;return ok;
}
