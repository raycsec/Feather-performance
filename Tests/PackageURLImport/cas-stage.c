#include "FeatherSnapshot.h"
#include <stdio.h>
#include <string.h>
int main(int argc,char **argv){
    if(argc!=5) return 2;
    FSSnapshotStats st={0};
    int op=!strcmp(argv[1],"capture")?FS_CAPTURE:!strcmp(argv[1],"restore")?FS_RESTORE:!strcmp(argv[1],"verify")?FS_VALIDATE:0;
    if(!op)return 2;
    int e=fs_snapshot(op,argv[2],argv[3],op==FS_VALIDATE?NULL:argv[4],NULL,NULL,NULL,&st);
    printf("{\"error\":%d,\"seal\":\"%s\",\"entries\":%llu,\"logical\":%llu}\n",e,st.manifest_sha256,
           (unsigned long long)st.entries,(unsigned long long)st.logical_bytes);
    return e?1:0;
}
