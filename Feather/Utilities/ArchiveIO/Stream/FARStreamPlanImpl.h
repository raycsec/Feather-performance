/* Included by FeatherArchiveIO.c, allowing both pathways to share the same
   pinned-reader, ZIP64 parser and strict path/shape validation. */
#include "FARStreamPlan.h"
struct FARNode {
    char *path;
    unz64_file_pos pos;
    uint64_t size;
    uint32_t crc, mode;
    int64_t mtime;
    unsigned char type;
    uint16_t key_offset; /* fits existing node padding; paths are < FAR_PATH */
};
struct FARStreamPlan {
    int fd;
    struct stat stamp;
    struct FARNode *nodes;
    char *names;
    size_t count, namesSize;
    int64_t implicitTime;
    uint64_t logical, entries;
};
static unsigned fold_ascii(unsigned c){return c>='A'&&c<='Z'?c+32:c;}
static int path_order(const char *a,const char *b){
    for(;;++a,++b){
        unsigned x=(unsigned char)*a,y=(unsigned char)*b;
        x=x=='/'?1:fold_ascii(x);y=y=='/'?1:fold_ascii(y);
        if(x!=y)return x<y?-1:1;
        if(!x)return 0;
    }
}
// Raw bytes remain the identity. Only non-ASCII names need a separately
// pooled key; path_order folds ASCII in place for all other nodes.
static const char *node_key(const struct FARNode *n){return n->path+n->key_offset;}
static int comparison_path(const char *raw,char *out,size_t cap,size_t *bytes){
    *bytes=0;
    int nonascii=0;for(const unsigned char *t=(const unsigned char*)raw;*t;t++)if(*t>=127){nonascii=1;break;}
    if(!nonascii)return 1;
    const char *p=raw;size_t used=0;
    for(;;){
        const char *next=strchr(p,'/');size_t n=next?(size_t)(next-p):strlen(p);
        char key[FP_KEY_MAX];if(!fp_key(p,n,key))return 0;
        size_t k=strlen(key);
        if(out){if(used>=cap || k>=cap-used)return 0;memcpy(out+used,key,k);out[used+k]=next?'/':0;}
        used+=k+1;if(!next)break;p=next+1;
    }
    *bytes=used;return 1;
}
static void nswitch(struct FARNode *a,struct FARNode *b){struct FARNode t=*a;*a=*b;*b=t;}
static void plan_sift(struct FARNode *nodes,size_t base,size_t n){
    for(;;){size_t i=2*base+1;if(i>=n)return;
        if(i+1<n && path_order(node_key(&nodes[i]),node_key(&nodes[i+1]))<0)++i;
        if(path_order(node_key(&nodes[base]),node_key(&nodes[i]))>=0)return;
        nswitch(&nodes[base],&nodes[i]);base=i;
    }
}
/* In-place heapsort. No hidden temporary array proportional to the number
   of members: sorted metadata + pooled names is the entire index. */
static FARResult plan_sort(struct FARNode *nodes,size_t n,FARProgress cb,void *user){
    for(size_t i=n/2;i;){--i;plan_sift(nodes,i,n);if(!(i%512) && cb && cb(user,0,0))return FAR_CANCELLED;}
    while(n>1){--n;nswitch(nodes,&nodes[n]);plan_sift(nodes,0,n);
        if(!(n%512) && cb && cb(user,0,0))return FAR_CANCELLED;}
    return FAR_OK;
}
static int same_component(const char *a,const char *b,size_t n){
    for(size_t i=0;i<n;++i)if(fold_ascii((unsigned char)a[i])!=fold_ascii((unsigned char)b[i]))return 0;
    return 1;
}
static int conflict(const struct FARNode *previous,const struct FARNode *current){
    if(!previous)return 0;
    const char *a=previous->path,*b=current->path;
    const char *ka=node_key(previous),*kb=node_key(current);
    for(;;){
        const char *aa=strchr(a,'/'),*bb=strchr(b,'/'),*ak=strchr(ka,'/'),*bk=strchr(kb,'/');
        size_t an=aa?(size_t)(aa-a):strlen(a),bn=bb?(size_t)(bb-b):strlen(b);
        size_t ank=ak?(size_t)(ak-ka):strlen(ka),bnk=bk?(size_t)(bk-kb):strlen(kb);
        if(ank!=bnk || !same_component(ka,kb,ank))return 0;
        if(an!=bn || memcmp(a,b,an))return 1; /* independently spelled alias */
        if(!aa)return !bb || previous->type!='D';
        if(!bb)return 1;
        a=aa+1;b=bb+1;ka=ak+1;kb=bk+1;
    }
}
static unsigned le16(const unsigned char *p){return (unsigned)p[0]|((unsigned)p[1]<<8);}
static uint32_t le32(const unsigned char *p){return (uint32_t)le16(p)|((uint32_t)le16(p+2)<<16);}
/* Some STORE rewriters copy the central 0x5455 body verbatim into the
   local header: mtime is present, flags for optional atime/ctime remain set.
   Accept only the byte-identical, unambiguous central representation. This
   exception concerns timestamps, never a payload bound, path, CRC or size. */
static int matching_central_ut(const unsigned char *p,size_t n,const unsigned char *local){
    int found=0;
    while(n){
        if(n<4)return 0;
        unsigned tag=le16(p),len=le16(p+2);p+=4;n-=4;
        if(len>n)return 0;
        if(tag==0x5455){
            if(found || len!=5 || memcmp(p,local,5))return 0;
            found=1;
        }
        p+=len;n-=len;
    }
    return found;
}
static void note_plan_issue(FARPlanIssue *issue,FARZipPart part,const char *member,uint64_t where){
    if(!issue || issue->part!=FAR_ZIP_PART_NONE)return;
    issue->part=part;
    if(where<=INT64_MAX){issue->has_offset=1;issue->offset=where;}
    if(member){size_t len=strlen(member);if(len>0 && len<sizeof(issue->member))memcpy(issue->member,member,len+1);}
}
static int extras(const unsigned char *p,size_t n,int local,int64_t *mtime,
                  const unsigned char *central,size_t centralLen,size_t *fieldOffset){
    const unsigned char *begin=p;
    int fallback=0,seenUT=0,usedCompact=0;
    while(n){
        if(fieldOffset)*fieldOffset=(size_t)(p-begin);
        if(n<4)return -1;
        unsigned tag=le16(p),len=le16(p+2);p+=4;n-=4;
        if(len>n)return -1;
        if(tag==1){if(len>28 || (len&3))return -1;} /* ZIP64 sizes/offset */
        else if(tag==0x5455){ /* Extended timestamp, atime/ctime not inferred. */
            if(!len)return -1;
            unsigned flags=p[0];size_t expected=1;
            if(flags&~7u)fallback=1;
            if(flags&1)expected+=4;
            if(local && (flags&2))expected+=4;
            if(local && (flags&4))expected+=4;
            if(usedCompact)return -1;
            if(len!=expected){
                if(!local || seenUT || len!=5 || (flags!=3 && flags!=5 && flags!=7) ||
                   !matching_central_ut(central,centralLen,p))return -1;
                /* Imported by the existing checked staging path. Do not invent
                   missing optional times or silently change CAS semantics. */
                usedCompact=1;fallback=1;
            }
            seenUT=1;
            if(flags&1){int64_t value=(int64_t)(int32_t)le32(p+1);
                if(value<0)fallback=1;else *mtime=value;}
            if(local && (flags&6))fallback=1; /* stage complex timestamp sets */
        }else if(tag==0x7875 && len>=3 && p[0]==1){
            unsigned u=p[1]; if(!u || u>8 || 2u+u>=len)return -1;
            unsigned g=p[2+u];if(!g || g>8 || 3u+u+g!=len)return -1;
            uint64_t uid=0,gid=0;for(unsigned i=0;i<u;i++)uid|=(uint64_t)p[2+i]<<(8*i);
            for(unsigned i=0;i<g;i++)gid|=(uint64_t)p[3+u+i]<<(8*i);
            if(uid!=geteuid() || gid!=getegid())fallback=1;
        }else fallback=1;
        p+=len;n-=len;
    }
    return fallback;
}
static int64_t dos_mtime(uint32_t v,int64_t absent){
    if(!v)return absent;
    struct tm t={0};
    t.tm_year=(int)((v>>25)&127)+80;t.tm_mon=(int)((v>>21)&15)-1;t.tm_mday=(int)((v>>16)&31);
    t.tm_hour=(int)((v>>11)&31);t.tm_min=(int)((v>>5)&63);t.tm_sec=(int)(v&31)*2;
    if(t.tm_mon<0||t.tm_mon>11||t.tm_mday<1||t.tm_mday>31||t.tm_hour>23||t.tm_min>59||t.tm_sec>59)return -1;
    int month=t.tm_mon;time_t date=timegm(&t);return t.tm_mon==month?(int64_t)date:-1;
}
static int exact_at(int fd,void *out,size_t n,uint64_t pos){
    if(pos>INT64_MAX || n>(uint64_t)INT64_MAX-pos)return 0;
    size_t have=0;
    while(have<n){ssize_t got=far_pread(fd,(unsigned char *)out+have,n-have,(off_t)(pos+have));
        if(got<=0)return 0;
        have+=(size_t)got;
    }return 1;
}
/* Match the actual local header's byte name before its entry can contribute
   data; do not trust equal filename lengths alone. Common self-extracting
   ZIP preambles are handled via MiniZip's true positioned data offset. */
static FARResult local_fields(int fd,unzFile zip,const unz_file_info64 *m,const char *raw,
                              int64_t *mtime,int *fallback,const unsigned char *central,size_t centralLen,
                              const char *checkedMember,FARPlanIssue *issue){
    if(unzOpenCurrentFile(zip)!=UNZ_OK){
        note_plan_issue(issue,FAR_ZIP_PART_LOCAL,checkedMember,UINT64_MAX);
        return FAR_INVALID_ARCHIVE;
    }
    FARZipPart part=FAR_ZIP_PART_LOCAL;uint64_t where=UINT64_MAX;
    int extra=unzGetLocalExtrafield(zip,NULL,0);
    uint64_t data=unzGetCurrentFileZStreamPos64(zip);
    FARResult r=FAR_OK;
    if(extra<0 || data < (uint64_t)extra + m->size_filename + 30)r=FAR_INVALID_ARCHIVE;
    else{
        uint64_t start=data-(uint64_t)extra-m->size_filename-30;where=start;
        unsigned char header[30],name[FAR_PATH],buf[4096];
        if(!exact_at(fd,header,30,start)||le32(header)!=0x04034b50u||
           le16(header+6)!=(unsigned)m->flag||le16(header+8)!=(unsigned)m->compression_method||
           le16(header+26)!=m->size_filename||le16(header+28)!=(unsigned)extra||
           !exact_at(fd,name,m->size_filename,start+30)||memcmp(raw,name,m->size_filename))r=FAR_INVALID_ARCHIVE;
        else if((size_t)extra>sizeof(buf))*fallback=1;
        else if(extra){
            size_t field=0;where=data-(size_t)extra;part=FAR_ZIP_PART_EXTRA;
            if(!exact_at(fd,buf,(size_t)extra,where))r=FAR_INVALID_ARCHIVE;
            else{
                int result=extras(buf,(size_t)extra,1,mtime,central,centralLen,&field);
                if(result<0){where+=field;r=FAR_INVALID_ARCHIVE;}else if(result)*fallback=1;
            }
        }
    }
    /* For a nonempty file this is metadata-only; CRC is mandatory during
       replay. A claimed empty file/dir also has to pass its empty CRC. */
    if(unzCloseCurrentFile(zip)!=UNZ_OK && r==FAR_OK)r=FAR_INTEGRITY;
    if(r==FAR_INVALID_ARCHIVE)note_plan_issue(issue,part,checkedMember,where);
    return r;
}
static FARResult preflight_link(unzFile z,uint64_t size){
    if(size==0||size>=FAR_PATH)return FAR_INVALID_PATH;
    if(unzOpenCurrentFile(z)!=UNZ_OK)return FAR_INVALID_ARCHIVE;
    char target[FAR_PATH];uint64_t have=0;FARResult r=FAR_OK;
    for(;;){int n=unzReadCurrentFile(z,target+have,(unsigned)(FAR_PATH-have));
        if(n==0)break;
        if(n<0||(uint64_t)n>size-have){r=FAR_INTEGRITY;break;}
        have+=(uint64_t)n;
    }
    if(unzCloseCurrentFile(z)!=UNZ_OK && r==FAR_OK)r=FAR_INTEGRITY;
    if(r==FAR_OK && have!=size)r=FAR_INTEGRITY;
    if(r==FAR_OK && !safe_name(target,(size_t)have,0))r=FAR_INVALID_PATH;
    return r;
}
static int needs_parent(const char *previous,const char *path,size_t n){
    return !previous || strncmp(previous,path,n) || (previous[n]!='/' && previous[n]!=0);
}
void FARFreeStream(FARStreamPlan *plan){
    if(plan){free(plan->names);free(plan->nodes);free(plan);}
}

static FARResult prepare_plan(int fd,uint64_t budget,FARProgress cb,void *user,FARStreamPlan **out,FARStreamPlanInfo *info,int namesOnly,FARPlanIssue *issue){
    if(issue)memset(issue,0,sizeof(*issue));
    if(fd<0 || !out || *out || !info)return FAR_IO;
    memset(info,0,sizeof(*info));if(budget>(64u<<20))budget=64u<<20;
    FARStreamPlan *p=calloc(1,sizeof(*p));if(!p)return FAR_IO;
    p->fd=fd;if(fstat(fd,&p->stamp)||!S_ISREG(p->stamp.st_mode)){FARFreeStream(p);return FAR_IO;}
    p->implicitTime=(int64_t)time(NULL);
    unzFile z=open_source(NULL,fd);
    if(!z){FARFreeStream(p);return FAR_INVALID_ARCHIVE;}
    FARResult r=FAR_INVALID_ARCHIVE;int fallback=0;
    unz_global_info64 global;
    if(unzGetGlobalInfo64(z,&global)!=UNZ_OK||!global.number_entry||global.number_disk_with_CD)goto end;
    if(global.number_entry>FAR_ENTRIES){r=FAR_LIMIT;goto end;}
    for(unsigned pass=0;pass<2;++pass){
        unz_file_info64 m;char raw[FAR_PATH],path[FAR_PATH];unsigned char extra[4096];
        struct FARLayout layout={0};uint64_t ordinal=0,total=0,cdBytes=0;
        size_t used=0,names=0;
        int rc=unzGoToFirstFile2(z,&m,raw,sizeof(raw),extra,sizeof(extra),NULL,0);
        for(;rc==UNZ_OK;rc=unzGoToNextFile2(z,&m,raw,sizeof(raw),extra,sizeof(extra),NULL,0)){
            if(++ordinal>global.number_entry){r=FAR_INVALID_ARCHIVE;goto end;}
            cdBytes+=46u+(uint64_t)m.size_filename+m.size_file_extra+m.size_file_comment;
            if(cdBytes>(UINT64_C(128)<<20)){r=FAR_LIMIT;goto end;}
            if(cb && cb(user,0,0)){r=FAR_CANCELLED;goto end;}
            if(!m.size_filename||m.size_filename>=FAR_PATH){r=FAR_INVALID_PATH;goto end;}
            memcpy(path,raw,m.size_filename);int kind,shape;size_t n;
            r=(FARResult)classify(&m,path,&kind,&n);if(r)goto end;
            r=map_layout(path,&n,kind,&shape);if(r)goto end;
            r=inspect_layout(&layout,path,n,kind,&m,shape);if(r)goto end;
            if(strncmp(path,"Payload/",8)||n==8)continue;
            char *relative=path+8;size_t len=n-8;if(relative[len-1]=='/')relative[--len]=0;
            size_t keyBytes=0;
            if(!comparison_path(relative,NULL,0,&keyBytes)){r=FAR_INVALID_PATH;goto end;}
            if(!pass){
                if(used==SIZE_MAX || names>SIZE_MAX-len-1-keyBytes){r=FAR_LIMIT;goto end;}
                if(m.uncompressed_size>(uint64_t)INT64_MAX-total){r=FAR_LIMIT;goto end;}
                if(kind==S_IFREG)total+=m.uncompressed_size;
                ++used;names+=len+1+keyBytes;
                unsigned depth=1;for(size_t i=0;i<len;++i){
                    unsigned c=(unsigned char)relative[i];
                    if(c=='/')++depth;
                }
                if(!namesOnly && kind==S_IFLNK){r=preflight_link(z,m.uncompressed_size);if(r)goto end;}
                if(depth>96 || kind==S_IFLNK || ((m.external_fa>>16)&07000u) || (m.flag&~(2u|4u|8u|2048u)))fallback=1;
                continue;
            }
            if(used>=p->count||len+1+keyBytes>p->namesSize-names){r=FAR_INTEGRITY;goto end;}
            struct FARNode *node=&p->nodes[used++];
            node->path=p->names+names;memcpy(node->path,relative,len+1);names+=len+1;
            if(keyBytes){
                node->key_offset=(uint16_t)(len+1);
                if(!comparison_path(relative,p->names+names,keyBytes,&keyBytes)){r=FAR_INTEGRITY;goto end;}
                names+=keyBytes;
            }
            node->type=kind==S_IFDIR?'D':'F';node->size=m.uncompressed_size;node->crc=(uint32_t)m.crc;
            if(namesOnly){
                int ignored=0;r=local_fields(fd,z,&m,raw,&node->mtime,&ignored,extra,m.size_file_extra<=sizeof(extra)?m.size_file_extra:0,path,issue);
                if(r)goto end;
                continue;
            }
            node->mode=(uint32_t)(m.external_fa>>16)&0777;
            if(node->mode<0400)node->mode=node->type=='D'?0755:0644;
            if(node->type=='D' && (node->mode & 0700u)!=0700u)fallback=1;
            node->mtime=dos_mtime((uint32_t)m.dosDate,p->implicitTime);
            if(node->mtime<0)fallback=1;
            if(m.size_file_extra>sizeof(extra))fallback=1;
            else{int e=extras(extra,m.size_file_extra,0,&node->mtime,NULL,0,NULL);if(e<0){note_plan_issue(issue,FAR_ZIP_PART_EXTRA,path,UINT64_MAX);r=FAR_INVALID_ARCHIVE;goto end;}if(e)fallback=1;}
            r=local_fields(fd,z,&m,raw,&node->mtime,&fallback,extra,m.size_file_extra<=sizeof(extra)?m.size_file_extra:0,path,issue);if(r)goto end;
            if(unzGetFilePos64(z,&node->pos)!=UNZ_OK){note_plan_issue(issue,FAR_ZIP_PART_CENTRAL,path,UINT64_MAX);r=FAR_INVALID_ARCHIVE;goto end;}
        }
        if(rc!=UNZ_END_OF_LIST_OF_FILE||ordinal!=global.number_entry){note_plan_issue(issue,FAR_ZIP_PART_CENTRAL,NULL,UINT64_MAX);r=FAR_INVALID_ARCHIVE;goto end;}
        r=finish_layout(&layout);if(r)goto end;
        if(!pass){
            if(used>SIZE_MAX/sizeof(*p->nodes) || used>budget/sizeof(*p->nodes) ||
               names>budget-used*sizeof(*p->nodes) || (!namesOnly&&fallback)){r=FAR_STREAM_FALLBACK;goto end;}
            p->count=used;p->namesSize=names;p->logical=total;
            p->nodes=calloc(used,sizeof(*p->nodes));p->names=malloc(names);
            if(!p->nodes||!p->names){r=FAR_IO;goto end;}
            memcpy(info->app_name,layout.root,strlen(layout.root)+1);
            info->index_bytes=used*sizeof(*p->nodes)+names;
        }else if(used!=p->count||names!=p->namesSize){r=FAR_INTEGRITY;goto end;}
    }
    r=plan_sort(p->nodes,p->count,cb,user);if(r)goto end;
    for(size_t i=0;i<p->count;i++){
        struct FARNode *node=&p->nodes[i],*prev=i?&p->nodes[i-1]:NULL;
        if(conflict(prev,node)){r=FAR_INVALID_PATH;goto end;}
        for(char *s=node->path;(s=strchr(s,'/'))!=NULL;++s)
            if(needs_parent(prev?prev->path:NULL,node->path,(size_t)(s-node->path)))++p->entries;
        if(++p->entries>FAR_ENTRIES){r=FAR_LIMIT;goto end;}
    }
    if(!namesOnly&&fallback){r=FAR_STREAM_FALLBACK;goto end;}
    struct stat last;if(fstat(fd,&last)||!unchanged(p->stamp,last)){r=FAR_INTEGRITY;goto end;}
    info->regular_bytes=p->logical;info->entry_count=p->entries;*out=p;p=NULL;r=FAR_OK;
end:
    unzClose(z);FARFreeStream(p);return r;
}

FARResult FARPrepareStream(int fd,uint64_t budget,FARProgress cb,void *user,FARStreamPlan **out,FARStreamPlanInfo *info){
    return prepare_plan(fd,budget,cb,user,out,info,0,NULL);
}
FARResult FARPrepareStreamDetailed(int fd,uint64_t budget,FARProgress cb,void *user,FARStreamPlan **out,FARStreamPlanInfo *info,FARPlanIssue *issue){
    return prepare_plan(fd,budget,cb,user,out,info,0,issue);
}
static FARResult unicode_spelling_proof(int fd,FARProgress cb,void *user){
    FARStreamPlan *tmp=NULL;FARStreamPlanInfo info;
    FARResult r=prepare_plan(fd,32u<<20,cb,user,&tmp,&info,1,NULL);
    FARFreeStream(tmp);
    return r==FAR_STREAM_FALLBACK?FAR_LIMIT:r;
}

FARResult FARReplayStreamWithResume(FARStreamPlan *p,unsigned chunk,const FSSnapshotSink *sink,void *sinkContext,
                          FARProgress cb,void *user,int *sinkErrno,FARResumeMember resume,FARReplayStats *stats){
    if(sinkErrno)*sinkErrno=0;
    if(stats)memset(stats,0,sizeof(*stats));
    if(!p||!sink||!sink->entry||!sink->bytes||!sink->end_file||(chunk!=(64u<<10)&&chunk!=FAR_BLOCK))return FAR_IO;
    struct stat last;
    if(fstat(p->fd,&last)||!unchanged(p->stamp,last))return FAR_INTEGRITY;
    unzFile z=open_source(NULL,p->fd);if(!z)return FAR_INVALID_ARCHIVE;
    unsigned char *buf=malloc(chunk);if(!buf){unzClose(z);return FAR_IO;}
    FARResult r=FAR_OK;uint64_t done=0,count=0;int err=0;
    if(cb && cb(user,0,p->logical)){r=FAR_CANCELLED;goto finish;}
    for(size_t i=0;i<p->count && r==FAR_OK;++i){
        if(cb && cb(user,done,p->logical)){r=FAR_CANCELLED;break;}
        struct FARNode *node=&p->nodes[i];const char *prev=i?p->nodes[i-1].path:NULL;
        for(char *s=node->path;(s=strchr(s,'/'))!=NULL;++s){
            if(!needs_parent(prev,node->path,(size_t)(s-node->path)))continue;
            *s=0;err=sink->entry(sinkContext,node->path,'D',0755,p->implicitTime,0,NULL);*s='/';
            if(err){r=FAR_IO;break;}++count;
        }
        if(r!=FAR_OK)break;
        err=sink->entry(sinkContext,node->path,node->type,node->mode,node->mtime,node->size,NULL);
        if(err){r=FAR_IO;break;}++count;
        if(node->type=='D')continue;
        unz_file_info64 current;
        char currentName[FAR_PATH];int currentKind,shape;size_t currentLen;
        if(unzGoToFilePos64(z,&node->pos)!=UNZ_OK ||
           unzGetCurrentFileInfo64(z,&current,currentName,sizeof(currentName),NULL,0,NULL,0)!=UNZ_OK){r=FAR_INVALID_ARCHIVE;break;}
        r=(FARResult)classify(&current,currentName,&currentKind,&currentLen);
        if(r==FAR_OK)r=map_layout(currentName,&currentLen,currentKind,&shape);
        if(r!=FAR_OK)break;
        if(strncmp(currentName,"Payload/",8)||strcmp(currentName+8,node->path)||
           currentKind!=S_IFREG||current.uncompressed_size!=node->size||current.crc!=node->crc){r=FAR_INTEGRITY;break;}
        if(resume){
            int restored=0;
            err=resume(sinkContext,count,node->crc,&restored);
            if(err){r=FAR_IO;break;}
            if(restored){
                if(restored!=1||node->size>p->logical-done){r=FAR_INTEGRITY;break;}
                done+=node->size;
                if(stats){stats->resumed_bytes+=node->size;stats->resumed_members++;}
                if(cb && cb(user,done,p->logical)){r=FAR_CANCELLED;break;}
                continue;
            }
        }
        if(unzOpenCurrentFile(z)!=UNZ_OK){r=FAR_INVALID_ARCHIVE;break;}
        /* MiniZip 2.1.2 copies every STORE byte in a scalar loop in
           unzReadCurrentFile. Its local-header parser is still authoritative:
           the position below includes any prepended executable. Read plain
           STORE from the same pinned FD directly, never a reopened path.
           Validate both lengths AND the entire CRC before end_file can seal
           or publish. Deflate/empty/other layouts retain the old reader. */
        uint64_t sent=0,offset=0;
        int stored=current.compression_method==0 && node->size>0 && !(current.flag & 1);
        uLong storeCRC=crc32(0L,Z_NULL,0);
        if(stored){
            offset=unzGetCurrentFileZStreamPos64(z);
            uint64_t archiveSize=(uint64_t)p->stamp.st_size;
            if(current.compressed_size!=node->size || !offset || offset>archiveSize ||
               node->size>archiveSize-offset)r=FAR_INTEGRITY;
        }
        while(r==FAR_OK){
            int n;
            if(stored){
                uint64_t left=node->size-sent;if(!left)break;
                n=(int)(left<chunk?left:chunk);
                if(!exact_at(p->fd,buf,(size_t)n,offset+sent)){r=FAR_INTEGRITY;break;}
                storeCRC=crc32(storeCRC,buf,(uInt)n);
            }else n=unzReadCurrentFile(z,buf,chunk);
            if(n==0)break;
            if(n<0 || (uint64_t)n>node->size-sent || (uint64_t)n>p->logical-done){r=FAR_INTEGRITY;break;}
            if(stats)stats->inflated_bytes+=(uint64_t)n;
            err=sink->bytes(sinkContext,buf,(size_t)n);if(err){r=FAR_IO;break;}
            sent+=(uint64_t)n;done+=(uint64_t)n;
            if(cb && cb(user,done,p->logical)){r=FAR_CANCELLED;break;}
        }
        if(unzCloseCurrentFile(z)!=UNZ_OK && r==FAR_OK)r=FAR_INTEGRITY;
        if(r!=FAR_OK)break;
        if(sent!=node->size || (stored && (uint32_t)storeCRC!=node->crc)){r=FAR_INTEGRITY;break;}
        err=sink->end_file(sinkContext);if(err){r=FAR_IO;break;}
    }
    if(r==FAR_OK && (done!=p->logical||count!=p->entries||fstat(p->fd,&last)||!unchanged(p->stamp,last)))r=FAR_INTEGRITY;
finish:
    if(sinkErrno)*sinkErrno=err;
    free(buf);unzClose(z);return r;
}

FARResult FARReplayStream(FARStreamPlan *p,unsigned chunk,const FSSnapshotSink *sink,void *sinkContext,
                          FARProgress cb,void *user,int *sinkErrno){
    return FARReplayStreamWithResume(p,chunk,sink,sinkContext,cb,user,sinkErrno,NULL,NULL);
}
