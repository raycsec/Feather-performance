#define _GNU_SOURCE
#include "FeatherExternalAppTree.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

static char base[1024],grant[2048],app[2048],stage[2048],file[2048],nested[2048],other[2048],out[2048];
static void path(char *p,size_t n,const char *a,const char *b){int k=snprintf(p,n,"%s/%s",a,b);assert(k>0&&(size_t)k<n);}
static void dir(const char *p){assert(!mkdir(p,0700));}
static void create(const char *p,const char *text,mode_t mode){
    int fd=open(p,O_CREAT|O_EXCL|O_RDWR,0600);
    if(fd<0)fprintf(stderr,"synthetic fixture create failed (%s): %s\n",strerror(errno),strrchr(p,'/')?strrchr(p,'/')+1:p);
    assert(fd>=0);
    assert(write(fd,text,strlen(text))==(ssize_t)strlen(text));assert(!fchmod(fd,mode));assert(!close(fd));
}
static FEAppTree *select_tree(void){FEAppTree *t=NULL;assert(!fe_app_tree_select(grant,&t,NULL,NULL));assert(t);return t;}
static uint64_t find(FEAppTree *t,const char *p){uint64_t i=UINT64_MAX;assert(!fe_app_tree_find(t,p,&i));return i;}
static int always_cancel(void *p){(void)p;return 1;}
typedef struct {int64_t previous,total;unsigned calls;int cancel;} Progress;
static void progress(void *ctx,int64_t done,int64_t total){Progress *p=ctx;assert(done>=p->previous&&done<=total);p->previous=done;p->total=total;p->calls++;}
static int cancel_when_started(void *ctx){return ((Progress*)ctx)->calls!=0;}
static void expect_bad(void){FEAppTree *t=NULL;assert(fe_app_tree_select(grant,&t,NULL,NULL)!=0);assert(!t);}
static void assert_data(const char *p,const char *want){char b[64]={0};int fd=open(p,O_RDONLY);assert(fd>=0);assert(read(fd,b,sizeof(b)-1)==(ssize_t)strlen(want));assert(!strcmp(b,want));close(fd);}
int main(int argc,char **argv){
    strcpy(base,"/tmp/feather-external-tree.XXXXXX");assert(mkdtemp(base));
    path(grant,sizeof(grant),base,"grant");dir(grant);
    path(app,sizeof(app),grant,"Fixture.app");dir(app);
    path(stage,sizeof(stage),base,"stage");dir(stage);
    path(file,sizeof(file),app,"original");create(file,"fixture",0444);
    path(nested,sizeof(nested),app,"PlugIns");dir(nested);
    path(other,sizeof(other),nested,"example.appex");dir(other);
    path(out,sizeof(out),other,"Info.plist");create(out,"fixture metadata",0600);
    FEAppTree *t=select_tree(),*t2=NULL;
    assert(fe_app_tree_count(t)==5&&fe_app_tree_bytes(t)==23);
    assert(!strcmp(fe_app_tree_name(t),"Fixture.app"));assert(!strcmp(fe_app_tree_path(t,0),""));
    assert(S_ISDIR(fe_app_tree_mode(t,0)));assert(S_ISREG(fe_app_tree_mode(t,find(t,"original"))));
    assert(!fe_app_tree_open(app,&t2,NULL,NULL)&&fe_app_tree_same(t,t2));fe_app_tree_close(t2);
    FEAppTreeIdentity id;assert(!fe_app_tree_identity(t,find(t,"original"),&id)&&id.size==7);
    int fd=-1;assert(!fe_app_tree_open_entry(t,0,&fd));assert(!fe_app_tree_check_entry(t,0,fd));close(fd);
    assert(!fe_app_tree_open_file(t,find(t,"original"),&fd));assert(!fe_app_tree_check_file(t,find(t,"original"),fd));close(fd);
    // Parent grant pins only the sole .app, tolerating unrelated Files activity.
    char sibling[2048],duplicate[2048];path(sibling,sizeof(sibling),grant,"note.txt");
    create(sibling,"ordinary Files sibling",0600);
    assert(!fe_app_tree_validate(t,NULL,NULL));assert(!fe_app_tree_check_root(t));
    path(duplicate,sizeof(duplicate),grant,"Another.app");dir(duplicate);
    assert(fe_app_tree_validate(t,NULL,NULL)==ESTALE);assert(!rmdir(duplicate));
    assert(!fe_app_tree_validate(t,NULL,NULL));assert(!unlink(sibling));
    assert(fe_app_tree_validate(t,always_cancel,NULL)==ECANCELED);
    assert(!fe_app_tree_validate(t,NULL,NULL));
    assert(!chmod(grant,0500));assert(fe_app_tree_validate(t,NULL,NULL)==ESTALE);
    assert(!chmod(grant,0700));assert(!fe_app_tree_validate(t,NULL,NULL));
    puts("parent grant: ordinary sibling tolerated; second app/access mutation rejected");
    FEAppTreeStageStats stats={0};Progress pr={0};
    FEAppTreeStageReason reason=FE_APP_STAGE_SPACE;
    int rc=fe_app_tree_stage(t,stage,"Fixture.app",0,NULL,progress,&pr,&stats);
    if(rc){
        assert(rc==ENOSPC);assert(stats.copied_bytes==0);
        // No same-volume clone on this host; ample actual free space and no consent.
        assert(fe_app_tree_stage_ex(t,stage,"Fixture.app",0,NULL,NULL,NULL,&stats,&reason)==ENOSPC);
        assert(stats.same_volume&&stats.copied_bytes==0&&reason==FE_APP_STAGE_COPY_BUDGET);
        char absent[2048];path(absent,sizeof(absent),stage,"Fixture.app");assert(access(absent,F_OK)!=0);
        puts("same-volume: unavailable clone + zero budget => COPY_BUDGET");
    }
    else {assert(stats.clone_bytes==23&&stats.copied_bytes==0&&pr.previous==23);char p[2048],f[2048],d[2048],n[2048];path(p,sizeof(p),stage,"Fixture.app");path(f,sizeof(f),p,"original");assert(!unlink(f));path(d,sizeof(d),p,"PlugIns");path(n,sizeof(n),d,"example.appex");path(f,sizeof(f),n,"Info.plist");assert(!unlink(f)&&!rmdir(n)&&!rmdir(d)&&!rmdir(p));}
    pr=(Progress){0};reason=FE_APP_STAGE_SPACE;
    assert(!fe_app_tree_stage_ex(t,stage,"Fixture.app",23,NULL,progress,&pr,&stats,&reason));
    assert(reason==FE_APP_STAGE_NONE);
    assert(stats.clone_bytes+stats.copied_bytes==23&&pr.previous==23);
    printf("small staging: cloned=%llu copied=%llu same-volume=%d\n",(unsigned long long)stats.clone_bytes,(unsigned long long)stats.copied_bytes,stats.same_volume);
    char p[2048],f[2048],d[2048],n[2048];path(p,sizeof(p),stage,"Fixture.app");path(f,sizeof(f),p,"original");
    fd=open(f,O_WRONLY|O_TRUNC);assert(fd>=0);assert(write(fd,"new",3)==3);close(fd);assert_data(file,"fixture");
    assert_data(f,"new");assert(!unlink(f));path(d,sizeof(d),p,"PlugIns");path(n,sizeof(n),d,"example.appex");path(f,sizeof(f),n,"Info.plist");assert(!unlink(f)&&!rmdir(n)&&!rmdir(d)&&!rmdir(p));
    if(argc==2){
        struct stat ss,ds;assert(!stat(app,&ss)&&!stat(argv[1],&ds));
        if(ss.st_dev!=ds.st_dev){
            path(p,sizeof(p),argv[1],"Cross.app");
            assert(fe_app_tree_stage(t,argv[1],"Cross.app",22,NULL,NULL,NULL,&stats)==ENOSPC);
            assert(!stats.same_volume&&stats.copied_bytes==0&&access(p,F_OK)!=0);
            assert(fe_app_tree_stage_ex(t,argv[1],"Cross.app",0,NULL,NULL,NULL,&stats,&reason)==ENOSPC);
            assert(reason==FE_APP_STAGE_COPY_BUDGET&&!stats.same_volume&&stats.copied_bytes==0&&access(p,F_OK)!=0);
            assert(fe_app_tree_stage_ex(t,argv[1],"Cross.app",22,NULL,NULL,NULL,&stats,&reason)==ENOSPC);
            assert(reason==FE_APP_STAGE_COPY_BUDGET&&!stats.same_volume&&stats.copied_bytes==0&&access(p,F_OK)!=0);
            pr=(Progress){0};assert(!fe_app_tree_stage_ex(t,argv[1],"Cross.app",23,NULL,progress,&pr,&stats,&reason));
            assert(reason==FE_APP_STAGE_NONE&&!stats.same_volume&&stats.clone_bytes==0&&stats.copied_bytes==23&&pr.previous==23);
            path(f,sizeof(f),p,"original");assert_data(f,"fixture");assert(!unlink(f));
            path(d,sizeof(d),p,"PlugIns");path(n,sizeof(n),d,"example.appex");path(f,sizeof(f),n,"Info.plist");assert(!unlink(f)&&!rmdir(n)&&!rmdir(d)&&!rmdir(p));
            puts("cross-volume: verified preflight denial and exact 23 B fallback");
        }else puts("cross-volume: SKIP (test roots on same filesystem)");
    }
    path(p,sizeof(p),stage,"Fixture.app");
    pr=(Progress){0};reason=FE_APP_STAGE_COPY_BUDGET;
    assert(fe_app_tree_stage_ex(t,stage,"Fixture.app",23,cancel_when_started,progress,&pr,&stats,&reason)==ECANCELED);
    assert(reason==FE_APP_STAGE_NONE&&access(p,F_OK)!=0);
    // Explicitly reject private parent nested in source, including empty dirs.
    path(p,sizeof(p),app,"Empty");dir(p);assert(fe_app_tree_validate(t,NULL,NULL)!=0);fe_app_tree_close(t);t=select_tree();
    assert(fe_app_tree_stage(t,p,"Output.app",100,NULL,NULL,NULL,&stats)==EPERM);assert(!rmdir(p));fe_app_tree_close(t);
    // Generation detects mutation and symlinks/hard links/ambiguous aliases.
    t=select_tree();uint64_t original=find(t,"original");
    assert(!fe_app_tree_open_file(t,original,&fd));
    assert(!chmod(file,0600));assert(fe_app_tree_check_file(t,original,fd)!=0);
    close(fd);assert(fe_app_tree_validate(t,NULL,NULL)!=0);fe_app_tree_close(t);
    path(p,sizeof(p),app,"link");assert(!symlink("original",p));expect_bad();assert(!unlink(p));
    assert(!link(file,p));expect_bad();assert(!unlink(p));
    path(p,sizeof(p),app,"ORIGINAL");
    struct stat alias,raw;
    if(lstat(p,&alias)==0){
        // Standard case-insensitive APFS cannot create two distinct siblings
        // with these names. Prove it resolves to the untouched original.
        assert(!lstat(file,&raw)&&alias.st_dev==raw.st_dev&&alias.st_ino==raw.st_ino);
        assert_data(file,"fixture");
        int collision=open(p,O_CREAT|O_EXCL|O_RDWR,0600);assert(collision<0&&errno==EEXIST);
        puts("case-insensitive volume: original spelling resolves to identical inode; duplicate creation refused");
    }else{
        assert(errno==ENOENT);create(p,"duplicate",0600);expect_bad();assert(!unlink(p));
    }
    path(p,sizeof(p),app,"unsupported");assert(!mkfifo(p,0600));expect_bad();assert(!unlink(p));
    path(p,sizeof(p),grant,"Other.app");dir(p);expect_bad();assert(!rmdir(p));
    assert(!symlink(app,p));expect_bad();assert(!unlink(p));
    assert(fe_app_tree_select(grant,&t,always_cancel,NULL)==ECANCELED&&!t);
    // Sparse logical boundaries do not allocate the declared size. A clone
    // can be proven by the successful clone operation and isolated writes,
    // not by file sizes. No full-copy fallback permitted for these fixtures.
    path(p,sizeof(p),app,"Sparse");fd=open(p,O_CREAT|O_RDWR|O_EXCL,0600);assert(fd>=0);
    for(unsigned gib=20;gib<=30;gib+=10){
        off_t len=(off_t)gib*1024*1024*1024;assert(!ftruncate(fd,len));
        assert(pwrite(fd,"Q",1,len-1)==1);t=select_tree();
        assert(fe_app_tree_bytes(t)==(uint64_t)len+23);
        uint64_t i=find(t,"Sparse");int readfd=-1;assert(!fe_app_tree_open_file(t,i,&readfd));char c=0;assert(pread(readfd,&c,1,len-1)==1&&c=='Q');assert(!fe_app_tree_check_file(t,i,readfd));close(readfd);
        struct stat before;assert(!fstat(fd,&before)&&before.st_blocks<1024*1024);
        pr=(Progress){0};rc=fe_app_tree_stage(t,stage,"Fixture.app",0,NULL,progress,&pr,&stats);
        printf("%u GiB boundary: logical=%llu clone=%llu copied=%llu rc=%d\n",gib,(unsigned long long)stats.logical_bytes,(unsigned long long)stats.clone_bytes,(unsigned long long)stats.copied_bytes,rc);
        path(f,sizeof(f),stage,"Fixture.app");
        if(rc){assert(rc==ENOSPC&&stats.copied_bytes==0&&access(f,F_OK)!=0);}
        else {
            assert(stats.clone_bytes==(uint64_t)len+23&&stats.copied_bytes==0);
            char member[2048];path(member,sizeof(member),f,"Sparse");int dest=open(member,O_RDWR);assert(dest>=0);assert(pwrite(dest,"X",1,len-1)==1);close(dest);
            assert(pread(fd,&c,1,len-1)==1&&c=='Q');assert(!unlink(member));
            path(member,sizeof(member),f,"original");assert(!unlink(member));path(d,sizeof(d),f,"PlugIns");path(n,sizeof(n),d,"example.appex");path(member,sizeof(member),n,"Info.plist");assert(!unlink(member)&&!rmdir(n)&&!rmdir(d)&&!rmdir(f));
        }
        fe_app_tree_close(t);assert(!fstat(fd,&before)&&before.st_blocks<1024*1024);
    }
    if(argc==2){
        struct stat sourceStat,destStat;struct statvfs v;
        assert(!stat(app,&sourceStat)&&!stat(argv[1],&destStat)&&!statvfs(argv[1],&v));
        if(sourceStat.st_dev!=destStat.st_dev&&v.f_frsize&&v.f_bavail<=(UINT64_C(1)<<40)/v.f_frsize){
            uint64_t available=(uint64_t)v.f_bavail*v.f_frsize;
            uint64_t unavailable=available+(UINT64_C(1)<<30);
            // A sparse logical member exceeds measured actual destination capacity.
            // Do not allocate it and do not write any payload on the destination.
            assert(!ftruncate(fd,(off_t)unavailable));t=select_tree();
            path(f,sizeof(f),argv[1],"NoSpace.app");
            assert(fe_app_tree_stage_ex(t,argv[1],"NoSpace.app",UINT64_MAX,NULL,NULL,NULL,&stats,&reason)==ENOSPC);
            assert(reason==FE_APP_STAGE_SPACE&&!stats.same_volume&&stats.copied_bytes==0&&stats.clone_bytes==0&&access(f,F_OK)!=0);
            assert(fe_app_tree_stage_ex(t,argv[1],"NoSpace.app",0,NULL,NULL,NULL,&stats,&reason)==ENOSPC);
            assert(reason==FE_APP_STAGE_SPACE&&stats.copied_bytes==0&&access(f,F_OK)!=0);
            assert(fe_app_tree_stage(t,argv[1],"NoSpace.app",0,NULL,NULL,NULL,&stats)==ENOSPC);
            printf("real capacity: destination available=%llu required=%llu => SPACE before copy, regardless of budget\n",
                   (unsigned long long)available,(unsigned long long)fe_app_tree_bytes(t));
            fe_app_tree_close(t);
            struct stat allocated;assert(!fstat(fd,&allocated)&&allocated.st_blocks<1024*1024);
        }else puts("actual capacity preflight: SKIP (no safe distinct test root or >1 TiB destination)");
    }
    close(fd);assert(!unlink(p));assert(!unlink(file));assert(!unlink(out)&&!rmdir(other)&&!rmdir(nested)&&!rmdir(app)&&!rmdir(grant)&&!rmdir(stage)&&!rmdir(base));
    puts("external app tree tests passed");return 0;
}
