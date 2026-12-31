// Rebuildable seek index, not authority. Cold build walks ONLY the committed
// manifest stream, compares its complete seal, and never reads a payload object.
// Warm paging seeks at most 'limit' variable-length rows using fixed offsets.
#define CAT_NAME "catalog-v1"
#define CAT_TMP ".catalog-build-v1"
enum { CAT_PATH=(DEPTH+2)*256, CAT_LIMIT=128, CAT_READ_MAX=8*1024*1024 };
typedef struct {
    char magic[8],uuid[36]; Byte seal[32];
    uint64_t dev,ino,size,sec,ns,csec,cns,count,buckets,rowbytes;
    Byte checksum[32];
} CatHead;
typedef struct {
    uint64_t ordinal,prev,body,size,mtime;
    uint32_t type,mode,pathlen,linklen;
    Byte body_hash[32];
} CatRow;
typedef struct {int dir,rows,offsets,map,checks;CatHead h;} Catalog;
typedef struct {CatRow h;char path[CAT_PATH],link[PATH_MAX+1];} RowData;
static int preadn(int fd,void *buf,size_t n,uint64_t off){
    if(off>INT64_MAX-n)return 0;
    while(n){ssize_t k=pread(fd,buf,n,(off_t)off);if(k<0&&errno==EINTR)continue;if(k<=0)return 0;
        buf=(Byte*)buf+k;off+=(uint64_t)k;n-=(size_t)k;}return 1;
}
static int cat_file(int dir,const char *name,int flags){
    int fd=openat(dir,name,flags,0600);if(fd<0)return -1;
    struct stat s;if(fstat(fd,&s)||!S_ISREG(s.st_mode)){close(fd);errno=EBADMSG;return -1;}return fd;
}
static void cat_init(Catalog *c){memset(c,0,sizeof(*c));c->dir=c->rows=c->offsets=c->map=c->checks=-1;}
static void cat_close(Catalog *c){if(c->dir>=0)close(c->dir);if(c->rows>=0)close(c->rows);
    if(c->offsets>=0)close(c->offsets);
    if(c->map>=0)close(c->map);
    if(c->checks>=0)close(c->checks);
    cat_init(c);}
static int cat_identity(int v,const char *uuid,CatHead *h){
    memset(h,0,sizeof(*h));memcpy(h->magic,"FCAT02",7);memcpy(h->uuid,uuid,36);
    struct stat s;if(fstatat(v,"manifest",&s,AT_SYMLINK_NOFOLLOW)||!S_ISREG(s.st_mode)||s.st_size<52)return EBADMSG;
    h->dev=s.st_dev;h->ino=s.st_ino;h->size=(uint64_t)s.st_size;h->sec=(uint64_t)MT(s).tv_sec;h->ns=MT(s).tv_nsec;
    h->csec=(uint64_t)CT(s).tv_sec;h->cns=CT(s).tv_nsec;
    int f=cat_file(v,"seal",RF);if(f<0)return errno;
    int ok=!fstat(f,&s)&&s.st_size==32&&readn(f,h->seal,32);close(f);return ok?0:EBADMSG;
}
static uint64_t cat_bucket(const Catalog *c,const char *path){
    Byte key[32];sha(path,strlen(path),key);return lo64(key)&(c->h.buckets-1);
}
static void row_hash(const Catalog *c,const CatRow *r,const char *p,const char *l,Byte out[32]){
    Hash h;hinit(&h);hadd(&h,c->h.seal,32);hadd(&h,r,sizeof(*r));hadd(&h,p,r->pathlen);
    if(r->linklen)hadd(&h,l,r->linklen);
    hend(&h,out);
}
static int cat_add(void *ctx,const char *full,char type,uint64_t mode,int64_t mtime,uint64_t size,const char *link,uint64_t body,const Byte *digest){
    Catalog *c=ctx;const char *path=strchr(full,'/');if(!path||!*++path)return EINVAL;
    CatRow r={0};r.type=(unsigned)type;r.mode=(uint32_t)mode;r.size=size;r.mtime=(uint64_t)mtime;r.body=body;
    r.pathlen=(uint32_t)strlen(path);r.linklen=link?(uint32_t)strlen(link):0;r.ordinal=c->h.count;
    if(!r.pathlen||r.pathlen>=CAT_PATH||r.linklen>=PATH_MAX)return ENAMETOOLONG;
    if(digest)memcpy(r.body_hash,digest,32);
    uint64_t bucket=cat_bucket(c,path),off=c->h.rowbytes,head=off+1;
    if(!preadn(c->map,&r.prev,8,bucket*8))return EIO;
    Byte h[32];row_hash(c,&r,path,link,h);
    if(!writen(c->rows,&r,sizeof(r))||!writen(c->rows,path,r.pathlen)||(link&&!writen(c->rows,link,r.linklen))||
       !writen(c->rows,h,32)||!writen(c->offsets,&off,8)||pwrite(c->map,&head,8,(off_t)bucket*8)!=8)return errno?errno:EIO;
    c->h.count++;c->h.rowbytes+=sizeof(r)+r.pathlen+r.linklen+32;return 0;
}
// Verify only the touched 4 KiB bucket page when looking up a path. A
// legitimate miss must not rebuild or sequentially scan a multi-GB manifest.
static int bucket_page(Catalog *c,uint64_t offset,int writing,uint64_t index,uint64_t *head){
    Byte page[4096],stored[32],actual[32];uint64_t size=c->h.buckets*8-offset;
    if(size>sizeof(page))size=sizeof(page);
    if(!preadn(c->map,page,(size_t)size,offset))return EBADMSG;
    Hash h;hinit(&h);hadd(&h,c->h.seal,32);hadd(&h,&offset,sizeof(offset));hadd(&h,page,(size_t)size);hend(&h,actual);
    if(writing)return writen(c->checks,actual,32)?0:(errno?errno:EIO);
    if(!preadn(c->checks,stored,32,(offset/sizeof(page))*32)||memcmp(stored,actual,32))return EBADMSG;
    if(index<offset||index-offset>size-8)return EBADMSG;
    memcpy(head,page+index-offset,8);return 0;
}
static int cat_build(Job *j,int version,const char *uuid,const CatHead *source){
    Catalog c;cat_init(&c);c.h=*source;
    // Power-of-two buckets, estimated from manifest length. Maximum 4 MiB
    // sparse on-disk bucket table, never loaded as a whole.
    c.h.buckets=16;while(c.h.buckets<524288&&c.h.buckets<c.h.size/256)c.h.buckets*=2;
    if(!room(j,version,4096))return j->err;
    if(!erase(version,CAT_TMP,0)||mkdirat(version,CAT_TMP,0700))return errno;
    int e=0;c.dir=openat(version,CAT_TMP,DF);
    if(c.dir<0||(c.rows=cat_file(c.dir,"rows",WF))<0||(c.offsets=cat_file(c.dir,"offsets",WF))<0||(c.checks=cat_file(c.dir,"bucket-checks",WF))<0||
        (c.map=cat_file(c.dir,"buckets",O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW|O_CLOEXEC))<0||
        ftruncate(c.map,(off_t)c.h.buckets*8))e=errno;
    if(!e){j->catalog_add=cat_add;j->catalog_ctx=&c;j->op=FS_GC;
        memset(j->s,0,sizeof(*j->s));if(!replay(j,version,-1,uuid))e=j->err;
        close_stream(j);j->catalog_add=NULL;j->catalog_ctx=NULL;}
    if(!e){CatHead later;e=cat_identity(version,uuid,&later);if(!e&&memcmp(&later,source,offsetof(CatHead,count)))e=ESTALE;}
    for(uint64_t off=0;!e&&off<c.h.buckets*8;off+=4096)e=bucket_page(&c,off,1,0,NULL);
    if(!e){sha(&c.h,offsetof(CatHead,checksum),c.h.checksum);
        int f=cat_file(c.dir,"head",WF);if(f<0)e=errno;
        else{if(!writen(f,&c.h,sizeof(c.h)))e=errno;close(f);}}
    cat_close(&c);
    // This cache can be dropped after a crash. Never replace source manifest or objects.
    if(!e&&(!erase(version,CAT_NAME,0)||renameat(version,CAT_TMP,version,CAT_NAME)))e=errno;
    if(e)(void)erase(version,CAT_TMP,0);
    return e;
}
static int cat_open(int v,Catalog *c,const CatHead *src){
    c->dir=openat(v,CAT_NAME,DF);if(c->dir<0)return errno;
    int f=cat_file(c->dir,"head",RF);if(f<0)return errno;
    int ok=readn(f,&c->h,sizeof(c->h));close(f);Byte hash[32];sha(&c->h,offsetof(CatHead,checksum),hash);
    if(!ok||memcmp(hash,c->h.checksum,32)||memcmp(src,&c->h,offsetof(CatHead,count))||!c->h.buckets||
        c->h.buckets>524288||(c->h.buckets&(c->h.buckets-1))||c->h.count>INT64_MAX/8||c->h.rowbytes>INT64_MAX)return EBADMSG;
    if((c->rows=cat_file(c->dir,"rows",RF))<0||(c->offsets=cat_file(c->dir,"offsets",RF))<0||(c->checks=cat_file(c->dir,"bucket-checks",RF))<0||(c->map=cat_file(c->dir,"buckets",RF))<0)return errno;
    struct stat a,b,d;if(fstat(c->rows,&a)||fstat(c->offsets,&b)||fstat(c->map,&d))return errno;
    return (uint64_t)a.st_size==c->h.rowbytes&&(uint64_t)b.st_size==8*c->h.count&&(uint64_t)d.st_size==8*c->h.buckets?0:EBADMSG;
}
static int cat_row(Catalog *c,uint64_t off,RowData *r){
    if(off>=c->h.rowbytes||!preadn(c->rows,&r->h,sizeof(r->h),off))return EBADMSG;
    const CatRow *h=&r->h;if(h->ordinal>=c->h.count||!h->pathlen||h->pathlen>=sizeof(r->path)||h->linklen>=sizeof(r->link)||
        !(h->type=='F'||h->type=='L'||h->type=='D')||h->mode>07777||(h->prev&&h->prev-1>=off))return EBADMSG;
    uint64_t at=off+sizeof(*h);Byte digest[32],stored[32];
    if(!preadn(c->rows,r->path,h->pathlen,at)||!preadn(c->rows,r->link,h->linklen,at+h->pathlen)||
        !preadn(c->rows,stored,32,at+h->pathlen+h->linklen))return EBADMSG;
    r->path[h->pathlen]=r->link[h->linklen]=0;
    if(memchr(r->path,0,h->pathlen)||memchr(r->link,0,h->linklen))return EBADMSG;
    row_hash(c,h,r->path,r->link,digest);return memcmp(digest,stored,32)?EBADMSG:0;
}
typedef struct {
    const char *path,*generation;uint64_t ord,max;unsigned limit;
    FSPageVisit visit;int (*bytes)(void *,const void *,size_t);
    char *generation_out;uint64_t *next;int *more;
    int *stat_kind;uint64_t *stat_size;
    void *range_out;size_t range_count;uint64_t range_off;int seal_only;
} Query;
static int noop_entry(void *ctx,const char *p,int t,uint32_t m,int64_t time,uint64_t n,const char *link){
    (void)ctx;(void)p;(void)t;(void)m;(void)time;(void)n;(void)link;return 0;}
static int noop_end(void *ctx){(void)ctx;return 0;}
/* j->mf is positioned at the sealed file recipe. Hash its entire encoding
 * (including recorded file digest); load/verify reference and canonical object
 * bytes only for intersecting blocks. A range read is NOT whole-file validation.
 * Hold the preview locally until the generation/recipe checks have succeeded. */
static int cat_range(Job *j,const CatRow *r,Query *q) {
    if(q->range_off>r->size||q->range_count>r->size-q->range_off)return ERANGE;
    Byte *tmp=malloc(q->range_count);
    if(!tmp)return ENOMEM;
    uint64_t size=0,upper=q->range_off+q->range_count;size_t copied=0;
    hinit(&j->mh);
    int ok=u64(j,&size)&&size==r->size;
    for(uint64_t off=0;ok&&off<size;){
        size_t n=size-off>BLOCK?BLOCK:(size_t)(size-off);
        int touch=off<upper&&off+n>q->range_off;
        /* Same metadata-only decoding mode as a cold catalog build. Clearing
           catalog_add for a touched block enables the normal reference checks. */
        j->op=touch?FS_STREAM:FS_GC;j->catalog_add=touch?NULL:cat_add;
        ok=running(j)&&restore_block(j,n,NULL);j->catalog_add=NULL;
        if(ok&&touch){
            uint64_t first=off>q->range_off?off:q->range_off,last=off+n<upper?off+n:upper;
            size_t take=(size_t)(last-first);
            memcpy(tmp+copied,j->original+(size_t)(first-off),take);copied+=take;
        }
        off+=n;
    }
    Byte recorded[32],digest[32];
    if(ok)ok=raw(j,recorded,sizeof(recorded))&&copied==q->range_count;
    hend(&j->mh,digest);
    if(ok)ok=!memcmp(digest,r->body_hash,32)&&running(j);
    if(ok)memcpy(q->range_out,tmp,copied);
    free(tmp);return ok?0:(j->err?j->err:EBADMSG);
}
static int inspect_row(Job *j,int version,Catalog *c,Query *q,RowData *r){
    if(q->stat_kind){*q->stat_kind=(int)r->h.type;*q->stat_size=r->h.size;return 0;}
    if(r->h.type!='F')return EINVAL;
    if(!q->range_out&&r->h.size>q->max)return EFBIG;
    if(r->h.body>=c->h.size)return EBADMSG;
    int m=cat_file(version,"manifest",RF);if(m<0)return errno;
    if((j->refs=openat(version,"refs",DF))<0){close(m);return errno;}
    j->mf=fdopen(m,"rb");if(!j->mf){close(m);return errno;}
    if(fseeko(j->mf,(off_t)r->h.body,SEEK_SET))return errno;
    if(q->range_out)return cat_range(j,&r->h,q);
    FSSnapshotSink sink={noop_entry,q->bytes,noop_end};j->sink=&sink;j->op=FS_STREAM;j->total=r->h.size;
    j->s->logical_bytes=0;hinit(&j->mh);Meta meta={0};int e=replay_file(j,-1,&meta)?0:j->err;
    j->sink=NULL;Byte hash[32];hend(&j->mh,hash);
    if(!e&&(memcmp(hash,r->h.body_hash,32)||j->s->logical_bytes!=r->h.size))e=EBADMSG;
    return e;
}
static int query_cat(Job *j,int v,Catalog *c,Query *q,int *retry){
    RowData r;char seal[65];hex(c->h.seal,seal);int e=0;
    if(q->generation&&strcmp(q->generation,seal))return ESTALE;
    if(q->path){uint64_t head=0,i=cat_bucket(c,q->path)*8;if(bucket_page(c,i/4096*4096,0,i,&head)){*retry=1;return EBADMSG;}
        while(head){if(!running(j))return j->err;
            if((e=cat_row(c,head-1,&r))!=0){*retry=1;return e;}
            if(!strcmp(r.path,q->path))return inspect_row(j,v,c,q,&r);
            head=r.h.prev;}
        return ENOENT;
    }
    if(q->ord>c->h.count)return EINVAL;
    uint64_t end=q->ord+q->limit;if(end>c->h.count)end=c->h.count;
    // Validate all rows before emitting any callbacks, so cache repair cannot
    // duplicate rows already delivered. Retain only the offsets for this page.
    uint64_t offsets[CAT_LIMIT];
    for(uint64_t i=q->ord;i<end;i++){if(!running(j))return j->err;
        if(!preadn(c->offsets,&offsets[i-q->ord],8,8*i)||cat_row(c,offsets[i-q->ord],&r)||r.h.ordinal!=i){*retry=1;return EBADMSG;}}
    for(uint64_t i=q->ord;i<end;i++){if((e=cat_row(c,offsets[i-q->ord],&r)))return e;
        e=q->visit(j->ctx,r.path,(int)r.h.type,r.h.mode,(int64_t)r.h.mtime,r.h.size,r.h.linklen?r.link:NULL);if(e)return e;}
    strcpy(q->generation_out,seal);*q->next=end;*q->more=end<c->h.count;return 0;
}
static int catalog_request(const char *store,const char *uuid,Query *q,int (*cancel)(void *),void *ctx){
    if(!store||!uuid_ok(uuid))return EINVAL;
    int root=open(store,DF);if(root<0)return errno;
    Job *j=calloc(1,sizeof(*j));if(!j){close(root);return ENOMEM;}
    FSSnapshotStats s={0};j->s=&s;j->ctx=ctx;j->cancel=cancel;j->refs=j->objects=-1;memset(j->shards,-1,sizeof(j->shards));
    int e=0;
    for(int attempt=0;attempt<2;attempt++){
        int lock=attempt?LOCK_EX:LOCK_SH;
        while(flock(root,lock|LOCK_NB)){if(errno!=EINTR&&errno!=EAGAIN&&errno!=EWOULDBLOCK){e=errno;break;}
            if(!running(j)){e=j->err;break;}struct timespec t={0,50000000};nanosleep(&t,NULL);}
        if(e)break;
        int v=openat(root,uuid,DF);if(v<0){e=errno;break;}
        CatHead src;int retry=0;e=cat_identity(v,uuid,&src);
        if(!e&&q->seal_only){hex(src.seal,q->generation_out);close(v);break;}
        if(!e&&attempt)e=cat_build(j,v,uuid,&src);
        Catalog c;cat_init(&c);
        if(!e){e=cat_open(v,&c,&src);if(e)retry=e==ENOENT||e==EBADMSG;}
        if(!e&&q->path&&!q->stat_kind){j->objects=openat(root,"objects",DF);if(j->objects<0)e=errno;}
        if(!e)e=query_cat(j,v,&c,q,&retry);
        close_stream(j);cat_close(&c);close(v);
        if(j->objects>=0){close(j->objects);j->objects=-1;}
        if(!e||!retry||attempt)break;
        if(flock(root,LOCK_UN)){e=errno;break;}e=0;
    }
    for(int i=0;i<16;i++)if(j->shards[i]>=0)close(j->shards[i]);
    close(root);free(j);return e;
}
int fs_snapshot_page(const char *store,const char *uuid,const char *gen,uint64_t ord,unsigned limit,FSPageVisit visit,
                     int (*cancel)(void *),void *ctx,char out[65],uint64_t *next,int *more){
    if(!limit||limit>CAT_LIMIT||!visit||!out||!next||!more||(!gen&&ord))return EINVAL;
    Query q={.generation=gen,.ord=ord,.limit=limit,.visit=visit,.generation_out=out,.next=next,.more=more};
    return catalog_request(store,uuid,&q,cancel,ctx);
}
static int cat_valid_path(const char *path){
    if(!path||!*path||*path=='/'||strnlen(path,CAT_PATH)>=CAT_PATH)return 0;
    for(const char *p=path;*p;){const char *q=strchr(p,'/');size_t n=q?(size_t)(q-p):strlen(p);
        if(!n||n>255||(n==1&&*p=='.')||(n==2&&!memcmp(p,"..",2))||(q&&!q[1]))return 0;
        if(!q)break;
        p=q+1;}
    return 1;
}
static int cat_read(const char *store,const char *uuid,const char *gen,const char *path,uint64_t max,
                     int (*bytes)(void *,const void *,size_t),int (*cancel)(void *),void *ctx){
    if(!cat_valid_path(path)||max>CAT_READ_MAX||!bytes)return EINVAL;
    Query q={.path=path,.generation=gen,.max=max,.bytes=bytes};return catalog_request(store,uuid,&q,cancel,ctx);
}
int fs_snapshot_read_generation(const char *store,const char *uuid,const char *gen,const char *path,uint64_t max,
                     int (*bytes)(void *,const void *,size_t),int (*cancel)(void *),void *ctx){
    return gen?cat_read(store,uuid,gen,path,max,bytes,cancel,ctx):EINVAL;
}
int fs_snapshot_read(const char *store,const char *uuid,const char *path,uint64_t max,int (*bytes)(void *,const void *,size_t),
                     int (*cancel)(void *),void *ctx){
    return cat_read(store,uuid,NULL,path,max,bytes,cancel,ctx);
}
int fs_snapshot_member_stat(const char *store,const char *uuid,const char *gen,const char *path,
                            int *kind,uint64_t *size,int (*cancel)(void *),void *ctx){
    if(!gen||!kind||!size||!cat_valid_path(path))return EINVAL;
    Query q={.path=path,.generation=gen,.stat_kind=kind,.stat_size=size};return catalog_request(store,uuid,&q,cancel,ctx);
}
int fs_snapshot_read_range(const char *store,const char *uuid,const char *gen,const char *path,
                           uint64_t offset,void *buffer,size_t count,int (*cancel)(void *),void *ctx){
    if(!gen||!buffer||!count||count>65536||!cat_valid_path(path))return EINVAL;
    Query q={.path=path,.generation=gen,.range_out=buffer,.range_off=offset,.range_count=count};
    return catalog_request(store,uuid,&q,cancel,ctx);
}

int fs_snapshot_generation(const char *store,const char *uuid,char out[65],int (*cancel)(void *),void *ctx){
    if(!out)return EINVAL;
    Query q={.seal_only=1,.generation_out=out};return catalog_request(store,uuid,&q,cancel,ctx);
}
