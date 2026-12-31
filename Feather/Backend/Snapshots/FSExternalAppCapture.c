// Read a validated read-only directory into the existing transactional CAS.
// A private snapshot is the sole large persistent output.
#include "FSExternalAppCapture.h"
#include "FSSnapshotImport.h"
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#define CHUNK (64*1024)
#define MAX_PATH_BYTES 4096
int fs_snapshot_capture_external(const char *store,const char *uuid,const FEAppTree *tree,int policy,
    fe_app_cancel_cb cancelled,fe_app_progress_cb progress,void *context,FSSnapshotStats *stats){
    if(!store||!uuid||!tree||!stats)return EINVAL;
    memset(stats,0,sizeof(*stats));
    const char *app=fe_app_tree_name(tree);
    if(!app||strlen(app)>255)return EINVAL;
    int rc=fe_app_tree_validate(tree,cancelled,context);
    if(rc)return rc;
    uint64_t count=fe_app_tree_count(tree),total=fe_app_tree_bytes(tree);
    FSSnapshotImport *tx=NULL;
    rc=fs_snapshot_import_begin(store,uuid,total,count,policy,cancelled,progress,context,&tx);
    if(rc)return rc;
    const FSSnapshotSink *sink=fs_snapshot_import_sink();
    void *buffer=malloc(CHUNK);
    if(!buffer)rc=ENOMEM;
    for(uint64_t i=0;!rc&&i<count;i++){
        if(cancelled&&cancelled(context)){rc=ECANCELED;break;}
        const char *path=fe_app_tree_path(tree,i);
        if(!path){rc=EINVAL;break;}
        char full[MAX_PATH_BYTES];
        int n=snprintf(full,sizeof(full),"%s%s%s",app,i?"/":"",path);
        if(n<=0||(size_t)n>=sizeof(full)||(!i&&*path)){rc=ENAMETOOLONG;break;}
        int fd=-1;
        if((rc=fe_app_tree_open_entry(tree,i,&fd)))break;
        if(!(rc=fs_snapshot_import_native_entry(tx,full,fd))&&S_ISREG(fe_app_tree_mode(tree,i))){
            uint64_t left=fe_app_tree_size(tree,i);
            while(!rc&&left){
                if(cancelled&&cancelled(context)){rc=ECANCELED;break;}
                size_t request=left>CHUNK?CHUNK:(size_t)left;
                ssize_t got=read(fd,buffer,request);
                if(got<0&&errno==EINTR)continue;
                if(got<=0){rc=got<0?errno:ESTALE;break;}
                rc=sink->bytes(tx,buffer,(size_t)got);left-=(uint64_t)got;
            }
            if(!rc)rc=fe_app_tree_check_entry(tree,i,fd);
            if(!rc)rc=sink->end_file(tx);
        }else if(!rc)rc=fe_app_tree_check_entry(tree,i,fd);
        if(close(fd)&&!rc)rc=errno;
    }
    if(!rc)rc=fe_app_tree_validate(tree,cancelled,context);
    free(buffer);
    if(!rc)return fs_snapshot_import_commit(&tx,stats);
    (void)fs_snapshot_import_abort(&tx);
    return rc;
}
