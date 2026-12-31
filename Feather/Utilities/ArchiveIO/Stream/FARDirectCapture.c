#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include "FARDirectCapture.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <sys/types.h>
#ifdef __APPLE__
#include <sys/mount.h>
#else
#include <sys/statvfs.h>
#endif
#include <unistd.h>
struct watch {
    FARProgress fn;void *user;uint64_t done,total,nextCheck,reserve;
    int fs,io,stop;
};
static int check_room(int fd,uint64_t reserve){
#ifdef __APPLE__
    struct statfs s;if(fstatfs(fd,&s))return errno;uint64_t count=s.f_bavail,block=s.f_bsize;
#else
    struct statvfs s;if(fstatvfs(fd,&s))return errno;uint64_t count=s.f_bavail,block=s.f_frsize;
#endif
    if(!block)return EIO;
    if(count>UINT64_MAX/block)return 0;
    return count*block<reserve?ENOSPC:0;
}
static int progress_adapter(void *ctx,uint64_t done,uint64_t total){
    struct watch *w=ctx;w->done=done;w->total=total;
    if(w->fs>=0 && done>=w->nextCheck){
        w->io=check_room(w->fs,w->reserve);
        w->nextCheck=done+(4u<<20);
    }
    if(!w->stop && w->fn && w->fn(w->user,done,total))w->stop=1;
    return w->io || w->stop;
}
static int cancelled(void *ctx){
    struct watch *w=ctx;
    if(!w->stop && w->fn && w->fn(w->user,w->done,w->total))w->stop=1;
    return w->io || w->stop;
}
/* Most source bytes are counted by the reader. On a restart hit the CAS
 * actually rereads/validates each referenced block, so forward its own
 * measured bytes rather than jumping to 100% before verification. */
static void verified_progress(void *ctx,int64_t done,int64_t total){
    struct watch *w=ctx;
    if(done>=0 && total>=0 && (uint64_t)total==w->total && (uint64_t)done>w->done)
        (void)progress_adapter(w,(uint64_t)done,(uint64_t)total);
}
static int try_member(void *ctx,uint64_t ordinal,uint32_t crc,int *restored){
    return fs_snapshot_import_resume_member(ctx,ordinal,crc,restored);
}
static FARResult map_fs(int e){return e==ECANCELED?FAR_CANCELLED:(e==ENOSPC||e==EDQUOT)?FAR_DISK_SPACE:e==EBADMSG?FAR_INTEGRITY:FAR_IO;}
FARResult FARCaptureOriginalDetailed(FAIFile *pin,const char *store,const char *uuid,int policy,
                             uint64_t budget,unsigned chunk,uint64_t reserve,FARProgress cb,void *user,FARDirectCaptureResult *out,FARPlanIssue *issue){
    if(issue)memset(issue,0,sizeof(*issue));
    if(!out||!store||!uuid||!pin||policy<0||policy>2||(chunk!=(64u<<10)&&chunk!=(256u<<10)))return FAR_IO;
    memset(out,0,sizeof(*out));
    if(!FAIUnchanged(pin))return FAR_INTEGRITY;
    FARStreamPlan *plan=NULL;FARStreamPlanInfo info={0};
    struct watch w={.fn=cb,.user=user,.reserve=reserve,.fs=-1};
    FARResult r=FARPrepareStreamDetailed(FAIDescriptor(pin),budget,progress_adapter,&w,&plan,&info,issue);
    if(r!=FAR_OK)return r;
    FSSnapshotImport *tx=NULL;
    char parent[PATH_MAX];size_t n=strlen(store);
    if(!n||n>=sizeof(parent)){r=FAR_IO;goto end;}
    memcpy(parent,store,n+1);while(n>1 && parent[n-1]=='/')parent[--n]=0;
    char *slash=strrchr(parent,'/');if(!slash){r=FAR_IO;goto end;}
    if(slash==parent)slash[1]=0;else *slash=0;
    w.fs=open(parent,O_RDONLY|O_DIRECTORY|O_CLOEXEC);
    if(w.fs<0){out->sink_errno=errno;r=FAR_IO;goto end;}
    int disk=check_room(w.fs,reserve);
    if(disk){out->sink_errno=disk;r=disk==ENOSPC?FAR_PREFLIGHT_SPACE:FAR_IO;goto end;}
    w.total=info.regular_bytes;out->index_bytes=info.index_bytes;
    int e=fs_snapshot_import_begin(store,uuid,info.regular_bytes,info.entry_count,policy,cancelled,verified_progress,&w,&tx);
    if(e){out->sink_errno=e;r=map_fs(e);goto end;}
    uint8_t sha[32];uint64_t sourceBytes=0;
    int recorded=FAIRecordedOriginal(pin,sha,&sourceBytes);
    if(recorded){
        e=fs_snapshot_import_checkpoint_enable(tx,sha,sourceBytes,1);
        if(e){out->sink_errno=e;r=map_fs(e);goto end;}
    }
    int sinkErr=0;r=FARReplayStreamWithResume(plan,chunk,fs_snapshot_import_sink(),tx,progress_adapter,&w,&sinkErr,
                                             recorded?try_member:NULL,&out->replay);
    if(w.io){out->sink_errno=w.io;r=map_fs(w.io);}
    else if(sinkErr){out->sink_errno=sinkErr;r=map_fs(sinkErr);}
    if(r==FAR_OK && cancelled(&w))r=FAR_CANCELLED;
    if(r==FAR_OK && !FAIUnchanged(pin))r=FAR_INTEGRITY;
    if(r==FAR_OK){
        out->commit_attempted=1;
        e=fs_snapshot_import_commit(&tx,&out->snapshot);
        if(e){out->sink_errno=e;r=map_fs(e);}
    }
end:
    if(tx)out->abort_errno=fs_snapshot_import_abort(&tx);
    if(w.fs>=0)close(w.fs);
    FARFreeStream(plan);return r;
}

FARResult FARCaptureOriginal(FAIFile *pin,const char *store,const char *uuid,int policy,
                             uint64_t budget,unsigned chunk,uint64_t reserve,FARProgress cb,void *user,FARDirectCaptureResult *out){
    return FARCaptureOriginalDetailed(pin,store,uuid,policy,budget,chunk,reserve,cb,user,out,NULL);
}
