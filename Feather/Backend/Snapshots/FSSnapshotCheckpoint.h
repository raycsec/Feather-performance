// Optional restart at ONE completed and ZIP-CRC-verified regular member, not
// an inflater state or unfinished manifest. No payload copy, source URL,
// target library record, identity or install intent is persisted here.
#define CP_READY ".resume-v1"
#define CP_BUILD ".resume-build-v1"
enum { CP_HDR=168, CP_MIN=8*BLOCK, CP_MAX_BLOCKS=512, CP_TTL=24*60*60 };
typedef struct {Byte hdr[CP_HDR],keys[CP_MAX_BLOCKS][32],seal[32];} CPRecord;
struct FIResume {
    Byte source[32];uint64_t source_len,limit;uint32_t schema,actual_crc;unsigned blocks;
    int occupied,owned,offered,tracking;CPRecord rec;
};
static uint64_t cp_now(void){
#ifdef FEATHER_SNAPSHOT_TEST_CLOCK
    extern uint64_t fs_test_now(void);return fs_test_now();
#else
    time_t now=time(NULL);return now<=0?0:(uint64_t)now;
#endif
}
static uint64_t cp_budget(int fd){
    struct statvfs s;if(fstatvfs(fd,&s))return 0;
    uint64_t unit=s.f_frsize?s.f_frsize:s.f_bsize,avail=s.f_bavail;
    if(!unit)return 0;
    uint64_t free_bytes=avail>UINT64_MAX/unit?UINT64_MAX:avail*unit;
#ifdef FEATHER_SNAPSHOT_TEST_CAPACITY
    extern uint64_t fs_test_available_bytes(void);
    if(fs_test_available_bytes()<free_bytes)free_bytes=fs_test_available_bytes();
#endif
    return free_bytes>RESERVE?(free_bytes-RESERVE)/8:0;
}
static unsigned cp_count(uint64_t n){return (unsigned)((n+BLOCK-1)/BLOCK);}
static void cp_digest(CPRecord *r,unsigned blocks,Byte digest[32]){
    Hash h;hinit(&h);hadd(&h,r->hdr,CP_HDR);hadd(&h,r->keys,(size_t)blocks*32);hend(&h,digest);
}
static int cp_read(int d,CPRecord *r){
    int f=openat(d,"receipt",RF);if(f<0)return errno;
    struct stat st,after;int e=0;
    if(fstat(f,&st)||!S_ISREG(st.st_mode)||(st.st_mode&07777)!=0400||st.st_uid!=geteuid()||
       st.st_nlink!=1||!readn(f,r->hdr,CP_HDR))e=EBADMSG;
    uint64_t size=e?0:lo64(r->hdr+64);
    if(!e&&(memcmp(r->hdr,"FSCP01\0",8)||!lo64(r->hdr+40)||lo64(r->hdr+48)!=1||
       !lo64(r->hdr+56)||size<CP_MIN||size>(uint64_t)CP_MAX_BLOCKS*BLOCK||
       !lo64(r->hdr+72)||lo64(r->hdr+80)>UINT32_MAX))e=EBADMSG;
    if(!e){unsigned n=cp_count(size);Byte got[32];
        if(st.st_size!=(off_t)(CP_HDR+n*32+32)||!readn(f,r->keys,(size_t)n*32)||!readn(f,r->seal,32))e=EBADMSG;
        else{cp_digest(r,n,got);if(memcmp(got,r->seal,32))e=EBADMSG;}}
    if(!e&&(fstat(f,&after)||!same_marker(st,after)))e=ESTALE;
    close(f);return e;
}
static int cp_certificate(Job *j,int d,const char *n,const Byte key[32]){
    int dir=shard(j,key,0);if(dir<0)return errno;
    struct stat a,b;if(fstatat(d,n,&a,AT_SYMLINK_NOFOLLOW)||fstatat(dir,n,&b,AT_SYMLINK_NOFOLLOW))return errno;
    return S_ISREG(a.st_mode)&&(a.st_mode&07777)==0400&&a.st_uid==geteuid()&&
        a.st_dev==b.st_dev&&a.st_ino==b.st_ino&&a.st_nlink>=2?0:EBADMSG;
}
static int cp_dir(Job *j,const char *name,int *fd){
    *fd=openat(j->root,name,DF);if(*fd<0)return errno;
    struct stat a,b;
    if(fstat(*fd,&a)||fstat(j->root,&b)||!S_ISDIR(a.st_mode)||a.st_dev!=b.st_dev||
       a.st_uid!=geteuid()||(a.st_mode&07777)!=0700){close(*fd);*fd=-1;return EBADMSG;}
    return 0;
}
static int cp_shape(Job *j,int d,int partial,CPRecord *r){
    unsigned found=0;DIR *listp=list(d);if(!listp)return errno;int e=0;
    while(!e){
        struct dirent *v=next_entry(listp);if(!v){e=errno;break;}const char *n=v->d_name;
        if(!strcmp(n,"receipt")){
            struct stat st;if(fstatat(d,n,&st,AT_SYMLINK_NOFOLLOW)||!S_ISREG(st.st_mode)||st.st_uid!=geteuid()||
               st.st_nlink!=1||st.st_size<0||st.st_size>CP_HDR+32*(CP_MAX_BLOCKS+1)||
               ((st.st_mode&07777)!=0400&&!(partial&&(st.st_mode&07777)==0600)))e=EBADMSG;
        }else {Byte k[32];if(++found>CP_MAX_BLOCKS||!unhex(n,k)){e=EBADMSG;break;}
            if(!partial){unsigned cnt=cp_count(lo64(r->hdr+64)),i=0;for(;i<cnt;i++)if(!memcmp(k,r->keys[i],32))break;
                if(i==cnt){e=EBADMSG;break;}}
            e=cp_certificate(j,d,n,k);
        }
    }
    closedir(listp);
    if(!partial&&!e){unsigned cnt=cp_count(lo64(r->hdr+64));
        for(unsigned i=0;!e&&i<cnt;i++){char n[65];hex(r->keys[i],n);e=cp_certificate(j,d,n,r->keys[i]);}}
    return e;
}
// Reclaim only newly unreachable canonical keys named in THIS descriptor.
// If healthy versions or an in-flight transaction own an inode it is retained.
// This isolated Job cannot disturb the active writer's manifest, refs/cache
// or hash state. Caller already holds the exclusive root lease.
static int cp_collect_keys(Job *owner,CPRecord *r){
    unsigned count=cp_count(lo64(r->hdr+64));int any=0,e=0;
    for(unsigned i=0;i<count&&!any;i++){Byte *k=r->keys[i];int sub=shard(owner,k,0);char n[65];hex(k,n);
        struct stat st;if(sub<0||fstatat(sub,n,&st,AT_SYMLINK_NOFOLLOW)){if(errno!=ENOENT)return errno;}
        else if(st.st_nlink==1)any=1;}
    if(!any)return 0;
    Job *g=calloc(1,sizeof(*g));if(!g)return ENOMEM;
    FSSnapshotStats stats;g->s=&stats;g->op=FS_GC;g->root=dup(owner->root);g->objects=dup(owner->objects);
    g->stage=g->added=g->hints=g->refs=-1;memset(g->shards,-1,sizeof(g->shards));
    struct stat st;if(g->root<0||g->objects<0||fstat(g->root,&st))e=errno;
    if(!e&&!gc_versions(g,1))e=g->err;
    for(int pass=0;!e&&pass<2;pass++){
        uint64_t n=0,b=0;Byte dirty[16]={0};
        for(unsigned i=0;i<count&&!e;i++){Byte *k=r->keys[i];int sub=shard(g,k,0);char name[65];hex(k,name);struct stat hit;
            if(sub<0||fstatat(sub,name,&hit,AT_SYMLINK_NOFOLLOW)){if(errno!=ENOENT)e=errno;continue;}
            if(hit.st_nlink!=1)continue;
            if(!gc_one(g,sub,k[0]>>4,st.st_dev,name,pass,&n,&b))e=g->err;
            else dirty[k[0]>>4]=1;
        }
        if(pass)for(int i=0;i<16;i++)if(dirty[i]&&fsync(g->shards[i])&&!e)e=errno;
    }
    (void)job_close(g);return e;
}
// Only unlink an explicitly recognized receipt and verified canonical link
// names. Never recursively clear an unexpected subdirectory or user file.
static int cp_remove(Job *j,const char *name,const Byte *expected){
    int d=-1,e=cp_dir(j,name,&d);if(e)return e==ENOENT?(expected?ESTALE:0):e;
    CPRecord *r=calloc(1,sizeof(*r));if(!r){close(d);return ENOMEM;}
    int partial=!strcmp(name,CP_BUILD);
    int valid=0;
    if(!partial){e=cp_read(d,r);valid=!e;if(!e&&(!expected||memcmp(expected,r->seal,32)))e=ESTALE;}
    else valid=cp_read(d,r)==0;
    if(!e)e=cp_shape(j,d,partial,r);
    // Atomically mark a validated ready generation retired before removing
    // any link; a kill during cleanup leaves ONLY bounded build debris.
    if(!e&&!partial){
        if(rename_excl(j->root,CP_READY,j->root,CP_BUILD)||fsync(j->root))e=errno;
        else name=CP_BUILD;
    }
    DIR *p=e?NULL:list(d);if(!e&&!p)e=errno;
    while(!e){struct dirent *v=next_entry(p);if(!v){e=errno;break;}
        if(!strcmp(v->d_name,"receipt"))continue;
        if(unlinkat(d,v->d_name,0)){e=errno;break;}}
    if(p)closedir(p);
    if(!e&&valid)e=cp_collect_keys(j,r);
    if(!e&&unlinkat(d,"receipt",0)&&errno!=ENOENT)e=errno;
    free(r);close(d);
    if(!e&&(unlinkat(j->root,name,AT_REMOVEDIR)||fsync(j->root)))e=errno;
    return e;
}
static int cp_retired(CPRecord *r,uint64_t budget){
    uint64_t now=cp_now(),born=lo64(r->hdr+72);
    return !now||now<born||now-born>=CP_TTL||lo64(r->hdr+64)>budget;
}
// A normally running app does not need to revisit the same IPA or open
// Settings for the TTL/low-space policy to run. Never mutate on a reader.
// Fail closed on damaged checkpoint state but don't block unrelated writers:
// the explicit restart and maintenance APIs surface any relevant error.
static void cp_writer_recover(Job *j){
    if(cp_remove(j,CP_BUILD,NULL))return;
    int d=-1;if(cp_dir(j,CP_READY,&d))return;
    CPRecord *r=malloc(sizeof(*r));if(!r){close(d);return;}
    int retire=!cp_read(d,r)&&cp_retired(r,cp_budget(j->root));close(d);
    if(retire)(void)cp_remove(j,CP_READY,r->seal);
    free(r);
}
static int cp_existing(Job *j,CPRecord *r,int *found){
    *found=0;int d,e=cp_dir(j,CP_READY,&d);if(e)return e==ENOENT?0:e;
    e=cp_read(d,r);if(!e)e=cp_shape(j,d,0,r);close(d);
    if(!e)*found=1;
    return e;
}
int fs_snapshot_import_checkpoint_enable(FSSnapshotImport *t,const Byte source[32],uint64_t length,uint32_t schema){
    if(!t||!source||!length||schema!=1)return EINVAL;
    Job *j=t->j;if(!running(j))return j->err;
    if(t->cp||t->stats.entries)return import_errno(j,EINVAL);
    FIResume *c=t->cp=calloc(1,sizeof(*c));if(!c)return import_errno(j,ENOMEM);
    memcpy(c->source,source,32);c->source_len=length;c->schema=schema;c->limit=cp_budget(j->root);
    int e=cp_remove(j,CP_BUILD,NULL);
    if(!e)e=cp_existing(j,&c->rec,&c->occupied);
    if(!e&&c->occupied&&cp_retired(&c->rec,c->limit)){
        e=cp_remove(j,CP_READY,c->rec.seal);if(!e)c->occupied=0;
    }
    if(e)return import_errno(j,e);
    c->owned=c->occupied&&!memcmp(c->rec.hdr+8,source,32)&&lo64(c->rec.hdr+40)==length;
    return 0;
}
static void cp_attributes(FSSnapshotImport *t,Byte out[32]){
    Hash h;Byte numbers[32];pack64(numbers,t->entry_mode);pack64(numbers+8,(uint64_t)t->entry_mtime);
    pack64(numbers+16,t->expected);pack64(numbers+24,t->j->total);hinit(&h);hadd(&h,numbers,32);
    hadd(&h,t->active_path,strlen(t->active_path)+1);hadd(&h,t->leaf,strlen(t->leaf)+1);hend(&h,out);
}
static int cp_seal(FSSnapshotImport *t,const Byte fileSHA[32]){
    FIResume *c=t->cp;CPRecord *r=&c->rec;Job *j=t->j;c->tracking=0;
    uint64_t size=lo64(r->hdr+64);
    if(c->actual_crc!=(uint32_t)lo64(r->hdr+80)||c->blocks!=cp_count(size))return import_errno(j,EBADMSG);
    if(cp_budget(j->root)<size||!cp_now())return 0;
    // No alternate representation is manufactured just to make a resume hit.
    // If a block uses only range recipes and has no canonical whole block,
    // leave it on the ordinary full-inflate path.
    for(unsigned i=0;i<c->blocks;i++){
        Byte *k=r->keys[i];char n[65];hex(k,n);int dir=shard(j,k,0);struct stat st;
        if(dir<0||fstatat(dir,n,&st,AT_SYMLINK_NOFOLLOW)){if(errno==ENOENT)return 0;return import_errno(j,errno);}
        int e=cp_certificate(j,j->refs,n,k);if(e==ENOENT)return 0;if(e)return import_errno(j,e);
    }
    pack64(r->hdr+72,cp_now());memcpy(r->hdr+120,fileSHA,32);
#ifdef __APPLE__
    arc4random_buf(r->hdr+152,16);
#else
    if(getentropy(r->hdr+152,16))return import_errno(j,errno);
#endif
    cp_digest(r,c->blocks,r->seal);
    if(mkdirat(j->root,CP_BUILD,0700))return import_errno(j,errno);
    int d=-1,e=cp_dir(j,CP_BUILD,&d);Byte dirty[16]={0};
    for(unsigned i=0;!e&&i<c->blocks;i++){Byte *k=r->keys[i];char n[65];hex(k,n);
        if(linkat(j->refs,n,d,n,0)&&errno!=EEXIST)e=errno;
        if(!e)e=cp_certificate(j,d,n,k);
        dirty[k[0]>>4]=1;
    }
    for(int i=0;!e&&i<16;i++)if(dirty[i]&&fsync(j->shards[i]))e=errno;
    if(!e&&fsync(j->objects))e=errno;
    if(!e){int f=openat(d,"receipt",WF,0600);if(f<0)e=errno;
        else{if(!writen(f,r->hdr,CP_HDR)||!writen(f,r->keys,(size_t)c->blocks*32)||!writen(f,r->seal,32)||
                 fchmod(f,0400)||!durable(f))e=errno;
            if(close(f)&&!e)e=errno;}}
    if(!e&&fsync(d))e=errno;
    if(d>=0)close(d);
    if(!e&&rename_excl(j->root,CP_BUILD,j->root,CP_READY))e=errno;
    if(!e&&fsync(j->root))e=errno;
    if(e){(void)cp_remove(j,CP_BUILD,NULL);return import_errno(j,e);}
    c->owned=c->occupied=1;return 0;
}
int fs_snapshot_import_resume_member(FSSnapshotImport *t,uint64_t ordinal,uint32_t crc,int *restored){
    if(!t||!restored)return EINVAL;
    *restored=0;Job *j=t->j;if(!running(j))return j->err;
    FIResume *c=t->cp;if(!c)return 0;
    if(!t->file||t->buffered||t->remaining!=t->entry_size||!ordinal||ordinal!=t->stats.entries||c->offered)return import_errno(j,EBADMSG);
    c->offered=1;
    uint64_t size=t->remaining;
    if(size<CP_MIN||size>(uint64_t)CP_MAX_BLOCKS*BLOCK||size>c->limit)return 0;
    CPRecord *r=&c->rec;Byte attr[32];cp_attributes(t,attr);
    if(!c->occupied){
        memset(r->hdr,0,CP_HDR);memcpy(r->hdr,"FSCP01",7);memcpy(r->hdr+8,c->source,32);
        pack64(r->hdr+40,c->source_len);pack64(r->hdr+48,c->schema);pack64(r->hdr+56,ordinal);
        pack64(r->hdr+64,size);pack64(r->hdr+80,crc);memcpy(r->hdr+88,attr,32);
        c->tracking=1;c->actual_crc=0;c->blocks=0;return 0;
    }
    if(!c->owned||ordinal!=lo64(r->hdr+56))return 0;
    if(size!=lo64(r->hdr+64)||crc!=lo64(r->hdr+80)||memcmp(attr,r->hdr+88,32))return import_errno(j,EBADMSG);
    int d=-1,e=cp_dir(j,CP_READY,&d);if(e)return import_errno(j,e);
    uint32_t actual_crc=0;
    for(unsigned i=0;!e&&t->remaining;i++){
        if(!running(j)){e=j->err;break;}
        Byte *key=r->keys[i];char n[65];hex(key,n);
        e=cp_certificate(j,d,n,key);if(e)break;
        size_t len=0,k=t->remaining>BLOCK?BLOCK:(size_t)t->remaining;
        if(!load_obj(j,key,j->base,&len)){e=j->err;break;}
        if(len!=k){e=EBADMSG;break;}
        actual_crc=(uint32_t)crc32(actual_crc,j->base,(uInt)k);hadd(&t->file_hash,j->base,k);
        if(!reference(j,key,1)||!single(j,key,k)||!report(j,k)){e=j->err;break;}
        t->remaining-=k;
    }
    close(d);if(e)return import_errno(j,e);
    Byte hash[32];hend(&t->file_hash,hash);
    if(actual_crc!=crc||memcmp(hash,r->hdr+120,32))return import_errno(j,EBADMSG);
    if(!raw(j,hash,32))return j->err;
    t->file=0;*restored=1;return 0;
}
static int cp_maintenance(const char *store,const char *expected,char *token,uint64_t *bytes){
    if(!store||(!expected&&(!token||!bytes)))return EINVAL;
    if(token)token[0]=0;
    if(bytes)*bytes=0;
    Byte wish[32];if(expected&&!unhex(expected,wish))return EINVAL;
    int root=store_open(store,0);if(root<0)return errno==ENOENT?(expected?ESTALE:0):errno;
    if(flock(root,LOCK_EX|LOCK_NB)){int e=errno;close(root);return (e==EWOULDBLOCK||e==EAGAIN)?EBUSY:e;}
    Job *j=calloc(1,sizeof(*j));if(!j){close(root);return ENOMEM;}
    memset(j->shards,-1,sizeof(j->shards));j->root=root;j->refs=j->hints=j->stage=j->added=-1;
    j->objects=openat(root,"objects",DF);if(j->objects<0)fail(j,errno);
    CPRecord *r=malloc(sizeof(*r));int found=0,e=j->err?j->err:r?0:ENOMEM;
    if(!e&&!expected)e=cp_remove(j,CP_BUILD,NULL);
    if(!e)e=cp_existing(j,r,&found);
    if(!e&&expected){e=found&&!memcmp(wish,r->seal,32)?cp_remove(j,CP_READY,wish):ESTALE;}
    else if(!e&&found){
        if(cp_retired(r,cp_budget(root)))e=cp_remove(j,CP_READY,r->seal);
        else{hex(r->seal,token);*bytes=lo64(r->hdr+64);}
    }
    free(r);(void)job_close(j);return e;
}
int fs_snapshot_checkpoint_info(const char *store,char token[65],uint64_t *bytes){return cp_maintenance(store,NULL,token,bytes);}
int fs_snapshot_checkpoint_discard(const char *store,const char *expected){return expected?cp_maintenance(store,expected,NULL,NULL):EINVAL;}
