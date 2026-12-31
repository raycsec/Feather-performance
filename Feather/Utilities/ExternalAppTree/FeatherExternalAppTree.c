#define _GNU_SOURCE
#include "FeatherExternalAppTree.h"
#include "../PortablePath/FPPathKey.h"
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/types.h>
#include <fcntl.h>
#include <dirent.h>
#include <errno.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <stdio.h>
#include <limits.h>
#include <pthread.h>
#ifdef __APPLE__
#include <sys/clonefile.h>
#include <sys/attr.h>
#include <sys/xattr.h>
#define MT(s) ((s).st_mtimespec)
#define CT(s) ((s).st_ctimespec)
#else
#include <sys/ioctl.h>
#include <linux/fs.h>
#include <sys/xattr.h>
#define MT(s) ((s).st_mtim)
#define CT(s) ((s).st_ctim)
#endif
#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif
#define DF (O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
#define RF (O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
#define MAX_DEPTH 64
#define MAX_ENTRIES 100000
#define MAX_NAMES (32u*1024u*1024u)
#define MAX_PATH 4096
typedef struct {char *path; const char *name; size_t parent; struct stat st;} Entry;
typedef struct {pthread_mutex_t lock; struct stat checked;} GrantView;
struct FEAppTree {
    int root,grant;
    char *selection,*name;
    struct stat grant_st;
    GrantView *view;
    fe_app_progress_cb inventory_progress; void *inventory_context;
    Entry *entries;
    Entry **ordered;
    size_t n,cap,names,pending_names,pending_count;
    uint64_t bytes;
};
static int cancelled(fe_app_cancel_cb cb,void *ctx){return cb&&cb(ctx);}
static int time_equal(struct timespec a,struct timespec b){return a.tv_sec==b.tv_sec&&a.tv_nsec==b.tv_nsec;}
static int same(const struct stat *a,const struct stat *b){
    return a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_mode==b->st_mode&&
           a->st_uid==b->st_uid&&a->st_gid==b->st_gid&&a->st_nlink==b->st_nlink&&
           a->st_size==b->st_size&&time_equal(MT(*a),MT(*b))&&time_equal(CT(*a),CT(*b));
}
// Original spellings are always used for filesystem access and export.
static int component(const char *s){
    char key[FP_KEY_MAX];return fp_key(s,strlen(s),key);
}
static int acceptable(const struct stat *s,dev_t dev){
    if(s->st_dev!=dev)return EXDEV;
    if(s->st_mode&(S_ISUID|S_ISGID|S_ISVTX))return ENOTSUP;
    if(S_ISREG(s->st_mode))return s->st_nlink==1&&s->st_size>=0?0:ENOTSUP;
    return S_ISDIR(s->st_mode)?0:ENOTSUP;
}
static int statcheck(int fd,const struct stat *before){struct stat now;return fstat(fd,&now)?errno:(!same(before,&now)?ESTALE:0);}
static int append(FEAppTree *t,size_t parent,const char *name,struct stat st,size_t *out){
    if(t->n>=MAX_ENTRIES)return E2BIG;
    const char *prefix=t->n?t->entries[parent].path:"";
    size_t plen=strlen(prefix),nlen=strlen(name),total=plen+nlen+(plen?1:0)+1;
    if(total>MAX_PATH||total>MAX_NAMES-t->names)return E2BIG;
    if(S_ISREG(st.st_mode)&&(uint64_t)st.st_size>(uint64_t)INT64_MAX-t->bytes)return EOVERFLOW;
    if(t->n==t->cap){size_t cap=t->cap?t->cap*2:64;if(cap>MAX_ENTRIES)cap=MAX_ENTRIES;
        Entry *p=realloc(t->entries,cap*sizeof(*p));if(!p)return ENOMEM;t->entries=p;t->cap=cap;}
    char *p=malloc(total);if(!p)return ENOMEM;
    if(plen){memcpy(p,prefix,plen);p[plen]='/';memcpy(p+plen+1,name,nlen+1);}
    else memcpy(p,name,nlen+1);
    *out=t->n++;t->entries[*out]=(Entry){p,p+total-nlen-1,parent,st};t->names+=total;
    if(S_ISREG(st.st_mode))t->bytes+=(uint64_t)st.st_size;
    if(t->inventory_progress && (t->n==1 || !(t->n%64)))
        t->inventory_progress(t->inventory_context,(int64_t)t->n,-1);
    return 0;
}
// One allocation per sibling: raw name followed by its precomputed comparison key.
static const char *key_storage(const char *s){return s+strlen(s)+1;}
static const char *key_after(const char *s){const char *k=key_storage(s);return *k?k:s;}
static int namecmp(const void *a,const void *b){
    return strcmp(key_after(*(const char *const*)a),key_after(*(const char *const*)b));
}
static int scan(FEAppTree *t,int fd,size_t index,unsigned depth,fe_app_cancel_cb cb,void *ctx){
    if(depth>=MAX_DEPTH)return ELOOP;
    int dupfd=openat(fd,".",DF);if(dupfd<0)return errno;
    DIR *dir=fdopendir(dupfd);if(!dir){int e=errno;close(dupfd);return e;}
    char **names=NULL;size_t n=0,cap=0;int e=0;struct dirent *de;
    while(!e){
        if(cancelled(cb,ctx)){e=ECANCELED;break;}
        errno=0;de=readdir(dir);if(!de){e=errno;break;}
        if(!strcmp(de->d_name,".")||!strcmp(de->d_name,".."))continue;
        char key[FP_KEY_MAX];size_t rawBytes=strlen(de->d_name)+1;
        if(!fp_key(de->d_name,rawBytes-1,key)){e=EILSEQ;break;}
        const char *stored=strcmp(key,de->d_name)?key:""; // reuse identical original bytes
        size_t keyBytes=strlen(stored)+1,nameBytes=rawBytes+keyBytes;
        if(t->pending_count>=MAX_ENTRIES-t->n||nameBytes>MAX_NAMES-t->pending_names){e=E2BIG;break;}
        if(n==cap){size_t nc=cap?cap*2:32;char **p=realloc(names,nc*sizeof(*p));if(!p){e=ENOMEM;break;}names=p;cap=nc;}
        names[n]=malloc(nameBytes);if(!names[n]){e=ENOMEM;break;}
        memcpy(names[n],de->d_name,rawBytes);memcpy(names[n]+rawBytes,stored,keyBytes);n++;t->pending_count++;t->pending_names+=nameBytes;
    }
    closedir(dir);
    if(!e&&n>1){qsort(names,n,sizeof(*names),namecmp);for(size_t i=1;i<n;i++)if(!namecmp(&names[i-1],&names[i])){e=EILSEQ;break;}}
    for(size_t i=0;!e&&i<n;i++){
        if(cancelled(cb,ctx)){e=ECANCELED;break;}
        struct stat st;if(fstatat(fd,names[i],&st,AT_SYMLINK_NOFOLLOW)){e=errno;break;}
        if((e=acceptable(&st,t->entries[0].st.st_dev)))break;
        int sub=openat(fd,names[i],S_ISDIR(st.st_mode)?DF:RF);
        if(sub<0){e=errno;break;}
        size_t next;
        if(!(e=statcheck(sub,&st))&&!(e=append(t,index,names[i],st,&next))&&S_ISDIR(st.st_mode))
            e=scan(t,sub,next,depth+1,cb,ctx);
        if(!e)e=statcheck(sub,&st);
        close(sub);
    }
    for(size_t i=0;i<n;i++){t->pending_names-=strlen(names[i])+strlen(key_storage(names[i]))+2;t->pending_count--;free(names[i]);}
    free(names);
    if(!e)e=statcheck(fd,&t->entries[index].st);
    return e;
}
void fe_app_tree_close(FEAppTree *t){
    if(!t)return;
    if(t->root>=0)close(t->root);
    if(t->grant>=0)close(t->grant);
    if(t->view){pthread_mutex_destroy(&t->view->lock);free(t->view);}
    for(size_t i=0;i<t->n;i++)free(t->entries[i].path);
    free(t->ordered);free(t->entries);free(t->selection);free(t->name);free(t);
}
static FEAppTree *new_tree(const char *path){
    FEAppTree *t=calloc(1,sizeof(*t));if(!t)return NULL;
    t->root=t->grant=-1;t->selection=strdup(path);
    if(!t->selection){fe_app_tree_close(t);return NULL;}return t;
}
static int pathcmp(const void *a,const void *b){
    return strcmp((*(Entry *const*)a)->path,(*(Entry *const*)b)->path);
}
static int finish_tree(FEAppTree *t,FEAppTree **out,fe_app_cancel_cb cb,fe_app_progress_cb observe,void *ctx){
    t->inventory_progress=observe;t->inventory_context=ctx;
    struct stat st;size_t index=0;int e=fstat(t->root,&st)?errno:acceptable(&st,st.st_dev);
    if(!e)e=append(t,0,"",st,&index);
    if(!e)e=scan(t,t->root,0,0,cb,ctx);
    if(!e && observe && t->n>1 && t->n%64)observe(ctx,(int64_t)t->n,-1);
    t->inventory_progress=NULL;t->inventory_context=NULL;
    if(!e)e=fe_app_tree_validate(t,cb,ctx);
    if(!e){
        t->ordered=malloc(t->n*sizeof(*t->ordered));
        if(!t->ordered)e=ENOMEM;
        else {for(size_t i=0;i<t->n;i++)t->ordered[i]=&t->entries[i];qsort(t->ordered,t->n,sizeof(*t->ordered),pathcmp);}
    }
    if(e){fe_app_tree_close(t);return e;}*out=t;return 0;
}
static const char *basename_of(const char *p){const char *slash=strrchr(p,'/');return slash?slash+1:p;}
static int app_name(const char *name){size_t n=strlen(name);return n>4&&!strcasecmp(name+n-4,".app");}
static int open_reporting(const char *path,FEAppTree **out,fe_app_cancel_cb cb,fe_app_progress_cb observe,void *ctx){
    if(!path||!out)return EINVAL;
    *out=NULL;
    const char *name=basename_of(path);
    if(!component(name))return EILSEQ;
    FEAppTree *t=new_tree(path);if(!t)return ENOMEM;
    t->name=strdup(name);if(!t->name){fe_app_tree_close(t);return ENOMEM;}
    t->root=open(path,DF);if(t->root<0){int e=errno;fe_app_tree_close(t);return e;}
    return finish_tree(t,out,cb,observe,ctx);
}
int fe_app_tree_open(const char *path,FEAppTree **out,fe_app_cancel_cb cb,void *ctx){
    return open_reporting(path,out,cb,NULL,ctx);
}
int fe_app_tree_select(const char *path,FEAppTree **out,fe_app_cancel_cb cb,void *ctx){
    return fe_app_tree_select_reporting(path,out,cb,NULL,ctx);
}
int fe_app_tree_select_reporting(const char *path,FEAppTree **out,fe_app_cancel_cb cb,fe_app_progress_cb observe,void *ctx){
    if(!path||!out||!*path)return EINVAL;
    *out=NULL;
    // iOS directory URLs may have a trailing slash; strip it before nofollow.
    char *normalized=strdup(path);if(!normalized)return ENOMEM;
    size_t len=strlen(normalized);while(len>1&&normalized[len-1]=='/')normalized[--len]=0;
    if(app_name(basename_of(normalized))){int e=open_reporting(normalized,out,cb,observe,ctx);free(normalized);return e;}
    FEAppTree *t=new_tree(normalized);free(normalized);if(!t)return ENOMEM;
    int e=0;t->grant=open(t->selection,DF);
    if(t->grant<0){e=errno;goto done;}
    if(fstat(t->grant,&t->grant_st)){e=errno;goto done;}
    int listing=openat(t->grant,".",DF);if(listing<0){e=errno;goto done;}
    DIR *dir=fdopendir(listing);if(!dir){e=errno;close(listing);goto done;}
    size_t count=0;struct dirent *de;struct stat candidate;
    while(!e){
        if(cancelled(cb,ctx)){e=ECANCELED;break;}
        errno=0;de=readdir(dir);if(!de){e=errno;break;}
        if(++count>MAX_ENTRIES){e=E2BIG;break;}
        if(!app_name(de->d_name))continue;
        if(t->name){e=EEXIST;break;}
        if(!component(de->d_name)){e=EILSEQ;break;}
        if(fstatat(t->grant,de->d_name,&candidate,AT_SYMLINK_NOFOLLOW)){e=errno;break;}
        if(!S_ISDIR(candidate.st_mode)){e=ENOTSUP;break;}
        if((e=acceptable(&candidate,t->grant_st.st_dev)))break;
        t->name=strdup(de->d_name);if(!t->name){e=ENOMEM;break;}
    }
    closedir(dir);if(e)goto done;
    if(!t->name){e=ENOENT;goto done;}
    t->root=openat(t->grant,t->name,DF);if(t->root<0){e=errno;goto done;}
    if((e=statcheck(t->root,&candidate))||(e=statcheck(t->grant,&t->grant_st)))goto done;
    GrantView *view=calloc(1,sizeof(*view));if(!view){e=ENOMEM;goto done;}
    if((e=pthread_mutex_init(&view->lock,NULL))){free(view);goto done;}
    view->checked=t->grant_st;t->view=view;
    return finish_tree(t,out,cb,observe,ctx);
done:
    fe_app_tree_close(t);return e;
}
const char *fe_app_tree_name(const FEAppTree *t){return t?t->name:NULL;}
int fe_app_tree_same(const FEAppTree *a,const FEAppTree *b){
    if(!a||!b||strcmp(a->name,b->name)||a->n!=b->n||a->bytes!=b->bytes)return 0;
    for(size_t i=0;i<a->n;i++)if(strcmp(a->entries[i].path,b->entries[i].path)||!same(&a->entries[i].st,&b->entries[i].st))return 0;
    return 1;
}
int fe_app_tree_find(const FEAppTree *t,const char *relative,uint64_t *out){
    if(!t||!relative||!out)return EINVAL;
    size_t lo=0,hi=t->n;
    while(lo<hi){size_t m=lo+(hi-lo)/2;int c=strcmp(relative,t->ordered[m]->path);
        if(!c){*out=(uint64_t)(t->ordered[m]-t->entries);return 0;}
        if(c<0)hi=m;else lo=m+1;}
    return ENOENT;
}
int fe_app_tree_identity(const FEAppTree *t,uint64_t i,FEAppTreeIdentity *out){
    if(!t||i>=t->n||!out)return EINVAL;
    const struct stat *s=&t->entries[i].st;
    *out=(FEAppTreeIdentity){s->st_dev,s->st_ino,s->st_size,s->st_mode,s->st_uid,s->st_gid,s->st_nlink,
         MT(*s).tv_sec,MT(*s).tv_nsec,CT(*s).tv_sec,CT(*s).tv_nsec};
    return 0;
}
uint64_t fe_app_tree_count(const FEAppTree *t){return t?t->n:0;}
uint64_t fe_app_tree_bytes(const FEAppTree *t){return t?t->bytes:0;}
const char *fe_app_tree_path(const FEAppTree *t,uint64_t i){return t&&i<t->n?t->entries[i].path:NULL;}
uint64_t fe_app_tree_size(const FEAppTree *t,uint64_t i){return t&&i<t->n&&S_ISREG(t->entries[i].st.st_mode)?(uint64_t)t->entries[i].st.st_size:0;}
uint32_t fe_app_tree_mode(const FEAppTree *t,uint64_t i){return t&&i<t->n?(uint32_t)t->entries[i].st.st_mode:0;}
uint32_t fe_app_tree_output_mode(const FEAppTree *active,uint64_t i,const FEAppTree *original){
    uint32_t current=fe_app_tree_mode(active,i);uint64_t matched;
    const char *name=fe_app_tree_path(active,i);
    if(!current||!original||!name||fe_app_tree_find(original,name,&matched))return current;
    uint32_t old=fe_app_tree_mode(original,matched);
    return (old&S_IFMT)==(current&S_IFMT)?old:current;
}
static int open_entry(const FEAppTree *t,size_t i,int *result){
    size_t stack[MAX_DEPTH+1],n=0,k=i;
    while(k){if(n>=MAX_DEPTH)return ELOOP;stack[n++]=k;k=t->entries[k].parent;}
    int fd=fcntl(t->root,F_DUPFD_CLOEXEC,0);if(fd<0)return errno;
    int e=statcheck(fd,&t->entries[0].st);
    while(!e&&n){const Entry *a=&t->entries[stack[--n]];
        int next=openat(fd,a->name,S_ISDIR(a->st.st_mode)?DF:RF);
        if(next<0){e=errno;break;}close(fd);fd=next;e=statcheck(fd,&a->st);
    }
    if(e){close(fd);return e;}*result=fd;return 0;
}
int fe_app_tree_open_entry(const FEAppTree *t,uint64_t i,int *out){
    if(!t||i>=t->n||!out)return EINVAL;
    *out=-1;return open_entry(t,(size_t)i,out);
}
int fe_app_tree_check_entry(const FEAppTree *t,uint64_t i,int fd){
    if(!t||i>=t->n||fd<0)return EINVAL;
    return statcheck(fd,&t->entries[i].st);
}
int fe_app_tree_open_file(const FEAppTree *t,uint64_t i,int *out){
    if(!t||i>=t->n||!out||!S_ISREG(t->entries[i].st.st_mode))return EINVAL;
    *out=-1;return open_entry(t,(size_t)i,out);
}
int fe_app_tree_check_file(const FEAppTree *t,uint64_t i,int fd){
    if(!t||i>=t->n||fd<0||!S_ISREG(t->entries[i].st.st_mode))return EINVAL;
    return statcheck(fd,&t->entries[i].st);
}
// A parent grant names the one direct .app selected, not its unrelated
// siblings. Refresh the bounded uniqueness proof only when the parent changes.
// Never refresh the selected app's identity, grant ownership or access mode.
static int recheck_parent(const FEAppTree *t,const struct stat *named,fe_app_cancel_cb cb,void *ctx){
    const struct stat *original=&t->grant_st;
    if(named->st_dev!=original->st_dev||named->st_ino!=original->st_ino||
       named->st_mode!=original->st_mode||named->st_uid!=original->st_uid||named->st_gid!=original->st_gid)return ESTALE;
    int e=statcheck(t->grant,named);if(e)return e;
    if(same(original,named))return 0;
    GrantView *v=t->view;if(!v)return ESTALE;
    e=pthread_mutex_lock(&v->lock);if(e)return e;
    if(!same(&v->checked,named)){
        // Re-open the named directory with the ordinary current access grant.
        // Readdir at a private position; do not follow or read any sibling.
        int fd=open(t->selection,DF);DIR *d=NULL;
        if(fd<0)e=errno;
        else if(!(e=statcheck(fd,named))&&!(d=fdopendir(fd)))e=errno;
        if(d){
            size_t visited=0;int found=0;
            for(;;){
                if(cancelled(cb,ctx)){e=ECANCELED;break;}
                errno=0;struct dirent *de=readdir(d);if(!de){e=errno;break;}
                if(++visited>MAX_ENTRIES){e=E2BIG;break;}
                if(!app_name(de->d_name))continue;
                if(strcmp(de->d_name,t->name)||found++){e=ESTALE;break;}
            }
            if(!e&&!found)e=ESTALE;
            if(!e)e=statcheck(dirfd(d),named);
            closedir(d);
        }else if(fd>=0)close(fd);
        struct stat after;
        if(!e&&lstat(t->selection,&after))e=errno;
        if(!e&&!same(named,&after))e=ESTALE;
        if(!e)v->checked=*named;
    }
    pthread_mutex_unlock(&v->lock);return e;
}
static int check_selection(const FEAppTree *t,fe_app_cancel_cb cb,void *ctx){
    if(!t)return EINVAL;
    struct stat st;
    if(lstat(t->selection,&st))return errno;
    if(t->grant>=0){
        int e=recheck_parent(t,&st,cb,ctx);if(e)return e;
        if(fstatat(t->grant,t->name,&st,AT_SYMLINK_NOFOLLOW))return errno;
    }
    return same(&st,&t->entries[0].st)?0:ESTALE;
}
int fe_app_tree_check_selection(const FEAppTree *t){return check_selection(t,NULL,NULL);}
int fe_app_tree_check_root(const FEAppTree *t){
    if(!t)return EINVAL;
    int e=fe_app_tree_check_selection(t);return e?e:statcheck(t->root,&t->entries[0].st);
}
// Descriptor-scarce fallback: reopen the exact generation from the root for
// each entry as before. Only used if we cannot retain the bounded DFS stack.
static int validate_from_root(const FEAppTree *t,fe_app_cancel_cb cb,void *ctx){
    if(!t)return EINVAL;
    int e=check_selection(t,cb,ctx);if(e)return e;
    for(size_t i=0;i<t->n;i++){
        if(cancelled(cb,ctx))return ECANCELED;
        int fd;e=open_entry(t,i,&fd);if(e)return e;close(fd);
    }
    return check_selection(t,cb,ctx);
}
typedef struct {size_t index;int fd;} ValidationDir;
// Verify a retained directory at BOTH ends of its use and ensure its name
// still denotes the same generation from the still-pinned parent directory.
// A moved/deleted directory is not accepted just because its FD remains valid.
static int leave_validation_dir(const FEAppTree *t,const ValidationDir *parent,const ValidationDir *dir){
    const Entry *entry=&t->entries[dir->index];
    int e=statcheck(dir->fd,&entry->st);
    struct stat bound;
    if(!e && fstatat(parent->fd,entry->name,&bound,AT_SYMLINK_NOFOLLOW))e=errno;
    if(!e && !same(&bound,&entry->st))e=ESTALE;
    close(dir->fd);
    return e;
}
int fe_app_tree_validate(const FEAppTree *t,fe_app_cancel_cb cb,void *ctx){
    if(!t||!t->n)return EINVAL;
    int e=check_selection(t,cb,ctx);if(!e)e=statcheck(t->root,&t->entries[0].st);if(e)return e;
    ValidationDir dirs[MAX_DEPTH+1]={{0,t->root}};
    size_t level=0;
    // scan() freezes a pre-order tree. Open each child from its verified
    // parent instead of reopening the same ancestor chain for every sibling.
    for(size_t i=1;!e&&i<t->n;i++){
        if(cancelled(cb,ctx)){e=ECANCELED;break;}
        const Entry *a=&t->entries[i];
        while(level && dirs[level].index!=a->parent){
            e=leave_validation_dir(t,&dirs[level-1],&dirs[level]);level--;
            if(e)break;
        }
        if(e)break;
        if(dirs[level].index!=a->parent){e=EINVAL;break;}
        int isDir=S_ISDIR(a->st.st_mode);
        if(isDir && level==MAX_DEPTH){e=ELOOP;break;}
        int fd=openat(dirs[level].fd,a->name,isDir?DF:RF);
        if(fd<0){e=errno;break;}
        e=statcheck(fd,&a->st);
        if(!e && isDir){dirs[++level]=(ValidationDir){i,fd};}
        else close(fd);
    }
    while(level){
        int end=leave_validation_dir(t,&dirs[level-1],&dirs[level]);level--;
        if(end && (!e||e==EMFILE||e==ENFILE))e=end;
    }
    if(e==EMFILE||e==ENFILE)return validate_from_root(t,cb,ctx);
    if(!e && cancelled(cb,ctx))e=ECANCELED;
    if(!e)e=statcheck(t->root,&t->entries[0].st);
    return e?e:check_selection(t,cb,ctx);
}
static int owned_dir(int fd,struct stat *s){
    if(fstat(fd,s))return errno;
    if(!S_ISDIR(s->st_mode)||s->st_uid!=geteuid()||(s->st_mode&0077))return EPERM;
    return 0;
}
static int empty_dir(int fd){
    int x=openat(fd,".",DF);if(x<0)return errno;
    DIR *d=fdopendir(x);if(!d){int e=errno;close(x);return e;}
    int e=0;struct dirent *de;while(1){errno=0;de=readdir(d);if(!de){e=errno;break;}if(strcmp(de->d_name,".")&&strcmp(de->d_name,"..")){e=ENOTEMPTY;break;}}closedir(d);return e;
}
static int dest_parent(const FEAppTree *t,int root,size_t index,int *out){
    size_t stack[MAX_DEPTH+1],n=0,k=t->entries[index].parent;
    while(k){if(n>=MAX_DEPTH)return ELOOP;stack[n++]=k;k=t->entries[k].parent;}
    int fd=fcntl(root,F_DUPFD_CLOEXEC,0);if(fd<0)return errno;
    while(n){int sub=openat(fd,t->entries[stack[--n]].name,DF);
        if(sub<0){int e=errno;close(fd);return e;}close(fd);fd=sub;}
    *out=fd;return 0;
}
static int free_space(int fd,uint64_t needed){
    struct statvfs v;if(fstatvfs(fd,&v))return errno;
    if(v.f_frsize&&needed/v.f_frsize+(needed%v.f_frsize!=0)>(uint64_t)v.f_bavail)return ENOSPC;
    return v.f_frsize?0:EIO;
}
static int copy_preflight(int fd,uint64_t needed,uint64_t budget,FEAppTreeStageReason *reason){
    // Preserve the legacy errno ordering for callers without extended status.
    if(!reason&&needed>budget)return ENOSPC;
    int e=free_space(fd,needed);
    if(e){
        if(reason&&e==ENOSPC)*reason=FE_APP_STAGE_SPACE;
        return e;
    }
    if(needed>budget){
        if(reason)*reason=FE_APP_STAGE_COPY_BUDGET;
        return ENOSPC;
    }
    return 0;
}
static int clone_unsupported(int e){return e==EXDEV||e==ENOTSUP||e==EOPNOTSUPP||e==ENOSYS||e==EINVAL||e==ENOTTY||e==EPERM||e==EACCES;}
static int supported_metadata(int fd){
#ifdef __APPLE__
    ssize_t x=flistxattr(fd,NULL,0,0);
    struct stat st;
    if(fstat(fd,&st))return errno;
    if(st.st_flags)return ENOTSUP;
    struct attrlist l={.bitmapcount=ATTR_BIT_MAP_COUNT,.commonattr=ATTR_CMN_EXTENDED_SECURITY};
    struct {uint32_t size;attrreference_t acl;unsigned char data[1024];} a={0};
    if(fgetattrlist(fd,&l,&a,sizeof(a),FSOPT_REPORT_FULLSIZE))return errno;
    if(a.size>sizeof(a)||a.acl.attr_length)return ENOTSUP;
#else
    ssize_t x=flistxattr(fd,NULL,0);
#endif
    if(x<0)return errno;
    return x?ENOTSUP:0;
}
int fe_app_tree_validate_portable_metadata(const FEAppTree *t,fe_app_cancel_cb cb,void *ctx){
    if(!t)return EINVAL;
    int e=0;
    for(size_t i=0;!e&&i<t->n;i++){
        if(cancelled(cb,ctx))return ECANCELED;
        int fd;if(!(e=open_entry(t,i,&fd))){
            e=supported_metadata(fd);
            if(!e)e=statcheck(fd,&t->entries[i].st);
            close(fd);
        }
    }
    return e?e:fe_app_tree_check_selection(t);
}
static int copy_bytes(int from,int to,uint64_t size,const FEAppTree *t,FEAppTreeStageStats *stats,fe_app_cancel_cb cb,fe_app_progress_cb progress,void *ctx){
    unsigned char *buf=malloc(1024*1024);if(!buf)return ENOMEM;
    int e=0;uint64_t done=0;
    while(done<size){
        if(cancelled(cb,ctx)){e=ECANCELED;break;}
        size_t want=size-done>1024*1024?1024*1024:(size_t)(size-done);
        ssize_t n=read(from,buf,want);if(n<0&&errno==EINTR)continue;
        if(n<=0){e=n<0?errno:EIO;break;}
        for(ssize_t x=0;x<n;){ssize_t w=write(to,buf+x,(size_t)(n-x));if(w<0&&errno==EINTR)continue;
            if(w<=0){e=w<0?errno:EIO;break;}x+=w;stats->copied_bytes+=(uint64_t)w;
            if(progress)progress(ctx,(int64_t)(stats->copied_bytes+stats->clone_bytes),(int64_t)t->bytes);
        }
        if(e)break;
        done+=(uint64_t)n;
    }free(buf);return e;
}
// Delete only our exclusive output. Do not follow any link even during cleanup.
static void remove_tree(int fd){
    int x=openat(fd,".",DF);if(x<0)return;DIR *d=fdopendir(x);if(!d){close(x);return;}
    struct dirent *de;while((de=readdir(d))){if(!strcmp(de->d_name,".")||!strcmp(de->d_name,".."))continue;
        int sub=openat(fd,de->d_name,DF);if(sub>=0){remove_tree(sub);close(sub);(void)unlinkat(fd,de->d_name,AT_REMOVEDIR);}
        else (void)unlinkat(fd,de->d_name,0);
    }closedir(d);
}
int fe_app_tree_stage_ex(const FEAppTree *t,const char *parent,const char *name,uint64_t budget,
                         fe_app_cancel_cb cb,fe_app_progress_cb progress,void *ctx,FEAppTreeStageStats *stats,
                         FEAppTreeStageReason *reason){
    if(reason)*reason=FE_APP_STAGE_NONE;
    if(!t||!parent||!name||!stats||!component(name))return EINVAL;
    *stats=(FEAppTreeStageStats){.logical_bytes=t->bytes};
    int p=open(parent,DF);if(p<0)return errno;
    struct stat ps;int e=owned_dir(p,&ps);if(!e)e=empty_dir(p);
    if(!e)for(size_t i=0;i<t->n;i++)if(ps.st_dev==t->entries[i].st.st_dev&&ps.st_ino==t->entries[i].st.st_ino){e=EPERM;break;}
    if(!e)e=fe_app_tree_validate(t,cb,ctx);
    // Reject metadata this writable staging format cannot preserve consistently
    // regardless of clone/copy outcome. Source remains untouched.
    if(!e)e=fe_app_tree_validate_portable_metadata(t,cb,ctx);
    if(e){close(p);return e;}
    stats->same_volume=ps.st_dev==t->entries[0].st.st_dev;
    if(!stats->same_volume&&(e=copy_preflight(p,t->bytes,budget,reason))){close(p);return e;}
    if(mkdirat(p,name,0700)){e=errno;close(p);return e;}
    int root=openat(p,name,DF);if(root<0){e=errno;(void)unlinkat(p,name,AT_REMOVEDIR);close(p);return e;}
    if(progress)progress(ctx,0,(int64_t)t->bytes);
    for(size_t i=1;i<t->n&&!e;i++){
        if(cancelled(cb,ctx)){e=ECANCELED;break;}
        const Entry *a=&t->entries[i];int d=-1,src=-1,dst=-1;
        if((e=dest_parent(t,root,i,&d)))break;
        if(S_ISDIR(a->st.st_mode)){if(mkdirat(d,a->name,0700))e=errno;close(d);continue;}
        uint64_t size=(uint64_t)a->st.st_size;
        if((e=fe_app_tree_open_file(t,i,&src))){close(d);break;}
        int cloned=0;
        if(stats->same_volume){
#ifdef __APPLE__
            if(!fclonefileat(src,d,a->name,0)){cloned=1;dst=openat(d,a->name,RF);if(dst<0)e=errno;}
            else if(!clone_unsupported(errno))e=errno;
#else
            dst=openat(d,a->name,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
            if(dst<0)e=errno;
            else if(!ioctl(dst,FICLONE,src))cloned=1;
            else if(!clone_unsupported(errno))e=errno;
#endif
        }
        if(!e&&!cloned){
            if(!(e=copy_preflight(d,size,budget-stats->copied_bytes,reason))){
                if(dst<0)dst=openat(d,a->name,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
                if(dst<0)e=errno;
                else e=copy_bytes(src,dst,size,t,stats,cb,progress,ctx);
            }
        }
        struct stat ds;
        if(!e){if(fstat(dst,&ds))e=errno;
            else if(!S_ISREG(ds.st_mode)||ds.st_uid!=geteuid()||ds.st_nlink!=1||ds.st_size!=a->st.st_size||
                    (ds.st_dev==a->st.st_dev&&ds.st_ino==a->st.st_ino))e=EIO;}
        if(!e)e=fe_app_tree_check_file(t,i,src);
        if(!e&&fchmod(dst,0600|(a->st.st_mode&0777)))e=errno;
#ifdef __APPLE__
        // A clone may inherit read-only mode. Initially open read-only to
        // establish inode isolation; reopen for sync only after owner-write.
        if(!e&&cloned){
            int writable=openat(d,a->name,O_RDWR|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK);
            if(writable<0)e=errno;
            else {
                struct stat now;
                if(fstat(writable,&now))e=errno;
                else if(now.st_dev!=ds.st_dev||now.st_ino!=ds.st_ino||now.st_nlink!=1||!S_ISREG(now.st_mode))e=ESTALE;
                close(dst);dst=writable;
            }
        }
#endif
        if(!e&&fsync(dst))e=errno;
        if(!e&&cloned){stats->clone_bytes+=size;if(progress)progress(ctx,(int64_t)(stats->copied_bytes+stats->clone_bytes),(int64_t)t->bytes);}
        if(dst>=0)close(dst);
        close(src);close(d);
    }
    if(!e)e=fe_app_tree_validate(t,cb,ctx);
    if(!e&&cancelled(cb,ctx))e=ECANCELED;
    if(e){remove_tree(root);(void)unlinkat(p,name,AT_REMOVEDIR);}
    close(root);close(p);return e;
}

int fe_app_tree_stage(const FEAppTree *t,const char *parent,const char *name,uint64_t budget,
                      fe_app_cancel_cb cb,fe_app_progress_cb progress,void *ctx,FEAppTreeStageStats *stats){
    return fe_app_tree_stage_ex(t,parent,name,budget,cb,progress,ctx,stats,NULL);
}
