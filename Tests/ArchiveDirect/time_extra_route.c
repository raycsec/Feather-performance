/* Test driver for the production direct decision, pinned fallback reader and CAS.
 * Only caller-created private directories are used. Never modifies the input. */
#include "Stream/FARDirectCapture.h"
#include <inttypes.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
static int path(char out[PATH_MAX],const char *a,const char *b){
    int n=snprintf(out,PATH_MAX,"%s/%s",a,b);
    return n>=0&&n<PATH_MAX;
}
int main(int argc,char **argv){
    if(argc!=4||!argv[3][0]||strchr(argv[3],'/')||strchr(argv[3],'\\'))return 2;
    const char *id="1d3edfc3-738b-4b28-8570-2d8242c7be28";
    char store[PATH_MAX],stage[PATH_MAX],dest[PATH_MAX],payload[PATH_MAX],app[PATH_MAX];
    if(!path(store,argv[2],"cas")||!path(stage,argv[2],"stage")||!path(dest,argv[2],"restored")||
       !path(payload,stage,"Payload")||!path(app,payload,argv[3])||mkdir(dest,0700))return 3;
    FAIFile *pin=FAIOpen(argv[1]);if(!pin)return 4;
    unsigned char digest[32];uint64_t hashed=0;FARDirectCaptureResult direct={0};FARPlanIssue issue={0};
    if(FAIFingerprint(pin,digest,&hashed,64u<<10,NULL,NULL))return 5;
    FARResult status=FARCaptureOriginalDetailed(pin,store,id,1,32u<<20,64u<<10,0,NULL,NULL,&direct,&issue);
    FSSnapshotStats captured=direct.snapshot,verified={0},restored={0};
    int staged=-1,cas=-1,v=-1,r=-1;
    if(status==FAR_STREAM_FALLBACK){
        if(direct.commit_attempted||mkdir(stage,0700))return 6;
        staged=FARExtractPinnedIPA(FAIDescriptor(pin),stage,0,2,64u<<10,NULL,NULL);
        if(staged==FAR_OK&&FAIUnchanged(pin))cas=fs_snapshot_capture_policy(store,id,app,1,NULL,NULL,NULL,&captured);
    }
    if((status==FAR_OK||cas==0)&&FAIUnchanged(pin)){
        v=fs_snapshot(FS_VALIDATE,store,id,NULL,NULL,NULL,NULL,&verified);
        if(!v && !strcmp(captured.manifest_sha256,verified.manifest_sha256))
            r=fs_snapshot(FS_RESTORE,store,id,dest,NULL,NULL,NULL,&restored);
        if(!r && strcmp(restored.manifest_sha256,verified.manifest_sha256))return 7;
    }
    printf("{\"direct\":%d,\"stage\":%d,\"stageCapture\":%d,\"validate\":%d,\"restore\":%d,"
           "\"part\":%d,\"hasOffset\":%u,\"offset\":%" PRIu64 ",\"namedDataMember\":%d,"
           "\"hashedBytes\":%" PRIu64 ",\"logicalBytes\":%" PRIu64 ",\"sourceUnchanged\":%s}\n",
           status,staged,cas,v,r,issue.part,issue.has_offset,issue.offset,!strcmp(issue.member,"Payload/Test.app/files/data"),hashed,captured.logical_bytes,FAIUnchanged(pin)?"true":"false");
    FAIClose(pin);return 0;
}
