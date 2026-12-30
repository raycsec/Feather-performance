/* Only export from a private, uniquely owned package workspace into the
   app's own Documents/Archives on the same sandbox volume. No user-selected
   provider tree is a staging directory, cleanup root, or clone source. */
#ifndef __APPLE__
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#endif
#include "FARStreamWriter.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/clonefile.h>
#else
#include <sys/syscall.h>
#endif
static int move_new(int a,const char *name,int b,const char *dest){
#ifdef __APPLE__
    return renameatx_np(a,name,b,dest,RENAME_EXCL);
#else
    return (int)syscall(SYS_renameat2,a,name,b,dest,1);
#endif
}
static int valid_name(const char *n){
    if(!n)return 0;
    size_t len=strnlen(n,NAME_MAX+1);
    if(len<5||len>NAME_MAX||n[0]=='.'||strcmp(n+len-4,".ipa"))return 0;
    for(const unsigned char *p=(const unsigned char*)n;*p;p++)if(*p<' '||*p==127||*p=='/'||*p=='\\'||*p==':')return 0;
    return 1;
}
static int owns(int fd,int dir,const char *name){
    struct stat f,p;return !fstat(fd,&f)&&!fstatat(dir,name,&p,AT_SYMLINK_NOFOLLOW)&&p.st_ino==f.st_ino&&p.st_dev==f.st_dev;
}
int FARExportPrivateIPA(const char *workspace,const char *documents,const char *name,int exclusive,
                        int (*stop)(void *),void (*progress)(void *,int64_t,int64_t),void *ctx){
    if(!workspace||!documents||!valid_name(name))return EINVAL;
    if(stop&&stop(ctx))return ECANCELED;
    int flags=O_RDONLY|O_CLOEXEC|O_DIRECTORY|O_NOFOLLOW;
    int s=open(workspace,flags);if(s<0)return errno;
    int d=-1,a=-1,src=-1,out=-1,e=0,part=0;
    char temp[64];snprintf(temp,sizeof temp,".export-%08x%08x.part",arc4random(),arc4random());
    if((d=open(documents,flags))<0||(mkdirat(d,"Archives",0700)&&errno!=EEXIST)||(a=openat(d,"Archives",flags))<0){e=errno;goto done;}
    if((src=openat(s,"Package.ipa",O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK))<0){e=errno;goto done;}
    struct stat f,dir;
    if(fstat(src,&f)||fstat(a,&dir)){e=errno;goto done;}
    if(!S_ISREG(f.st_mode)||f.st_nlink!=1||f.st_size<=0){e=EINVAL;goto done;}
    if(f.st_dev!=dir.st_dev){e=EXDEV;goto done;} /* Never use an external provider as a scratch volume. */
    if(progress)progress(ctx,0,f.st_size);
    if(exclusive){
        if(stop&&stop(ctx)){e=ECANCELED;goto done;}
        if(!owns(a,d,"Archives")||!owns(src,s,"Package.ipa")){e=ESTALE;goto done;}
        if(fchmod(src,0600)||move_new(s,"Package.ipa",a,name))e=errno;
        goto done;
    }
#ifdef __APPLE__
    if(!fclonefileat(src,s,temp,0)){
        part=1;out=openat(s,temp,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);if(out<0){e=errno;goto done;}
    }else if(errno!=ENOTSUP&&errno!=EXDEV&&errno!=EINVAL&&errno!=ENOSYS){e=errno;goto done;}
#endif
    if(!part){
        out=openat(s,temp,O_WRONLY|O_CLOEXEC|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
        if(out<0){e=errno;goto done;}part=1;
        unsigned char buf[64*1024];off_t copied=0;uint64_t next=0;
        while(copied<f.st_size){
            if(stop&&stop(ctx)){e=ECANCELED;goto done;}
            if((uint64_t)copied>=next){
                next=(uint64_t)copied+(1u<<20);
                if(copied&&progress)progress(ctx,copied,f.st_size);
                struct statvfs space;if(fstatvfs(out,&space)){e=errno;goto done;}
                uint64_t unit=space.f_frsize?space.f_frsize:space.f_bsize;
                if(!unit||(uint64_t)space.f_bavail<( (65u<<20)+unit-1)/unit){e=ENOSPC;goto done;}
            }
            size_t want=f.st_size-copied>(off_t)sizeof buf?sizeof buf:(size_t)(f.st_size-copied);
            ssize_t n=read(src,buf,want);if(n<0&&errno==EINTR)continue;
            if(n<=0){e=n<0?errno:EIO;goto done;}
            ssize_t at=0;while(at<n){
                ssize_t k=write(out,buf+at,(size_t)(n-at));
                if(k<0&&errno==EINTR)continue;
                if(k<=0){e=k<0?errno:EIO;goto done;}at+=k;
            }
            copied+=n;
        }
    }
    struct stat copy;
    if(fstat(out,&copy)){e=errno;goto done;}
    if(copy.st_nlink!=1||copy.st_size!=f.st_size||(copy.st_dev==f.st_dev&&copy.st_ino==f.st_ino)){e=EIO;goto done;}
    if(fchmod(out,0600)||fsync(out)){e=errno;goto done;}
    if(stop&&stop(ctx)){e=ECANCELED;goto done;}
    if(!owns(a,d,"Archives")||!owns(out,s,temp)){e=ESTALE;goto done;}
    if(move_new(s,temp,a,name)){e=errno;goto done;}part=0;
done:
    if(!e&&progress)progress(ctx,f.st_size,f.st_size);
    if(part)unlinkat(s,temp,0);
    if(out>=0)close(out);
    if(src>=0)close(src);
    if(a>=0)close(a);
    if(d>=0)close(d);
    close(s);return e;
}
