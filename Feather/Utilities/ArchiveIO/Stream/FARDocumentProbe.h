/* Bounded directory inspection sharing the production pinned ZIP64 reader and
   canonical .app layout. Only Info.plist is inflated. No writes/extraction/index. */
FARResult FARProbeDocument(int fd,FARInfoProbe parse,void *ctx,FARProgress stop) {
    unzFile z=NULL; FARResult r=FAR_INVALID_ARCHIVE; uint8_t *bytes=NULL;
    if(fd<0||!parse||!(z=open_source(NULL,fd)))return r;
    unz_global_info64 g; unz64_file_pos pos; unz_file_info64 m;
    struct FARLayout layout={0}; char name[FAR_PATH],exe[NAME_MAX+1]={0},target[FAR_PATH];
    uint64_t entries=0,meta=0,pl=0;
    if(unzGetGlobalInfo64(z,&g)!=UNZ_OK||g.number_disk_with_CD)goto out;
    if(!g.number_entry){r=FAR_NO_APP;goto out;}
    if(g.number_entry>FAR_ENTRIES){r=FAR_LIMIT;goto out;}
    int rc=unzGoToFirstFile2(z,&m,name,sizeof(name),NULL,0,NULL,0);
    for(;rc==UNZ_OK;rc=unzGoToNextFile2(z,&m,name,sizeof(name),NULL,0,NULL,0)){
        if(stop && stop(ctx,0,0)){r=FAR_CANCELLED;goto out;}
        if(++entries>g.number_entry){r=FAR_INVALID_ARCHIVE;goto out;}
        meta+=46u+(uint64_t)m.size_filename+m.size_file_extra+m.size_file_comment;
        if(meta>(UINT64_C(128)<<20)){r=FAR_LIMIT;goto out;}
        int kind,shape,had=layout.info;size_t len=0;
        if((r=classify(&m,name,&kind,&len))!=FAR_OK||(r=map_layout(name,&len,kind,&shape))!=FAR_OK||
           (r=inspect_layout(&layout,name,len,kind,&m,shape))!=FAR_OK)goto out;
        if(!had && layout.info){
            if(m.compressed_size>(UINT64_C(5)<<20)||unzGetFilePos64(z,&pos)!=UNZ_OK){r=FAR_INVALID_INFO;goto out;}
            pl=m.uncompressed_size;
        }
    }
    if(rc!=UNZ_END_OF_LIST_OF_FILE||entries!=g.number_entry){r=FAR_INVALID_ARCHIVE;goto out;}
    if((r=finish_layout(&layout))!=FAR_OK)goto out;
    if(!pl||pl>(4u<<20)||unzGoToFilePos64(z,&pos)!=UNZ_OK||unzOpenCurrentFile(z)!=UNZ_OK){r=FAR_INVALID_INFO;goto out;}
    bytes=malloc((size_t)pl);r=bytes?FAR_OK:FAR_LIMIT;
    for(size_t n=0;r==FAR_OK&&n<pl;){
        if(stop && stop(ctx,0,0)){r=FAR_CANCELLED;break;}
        unsigned take=(unsigned)((pl-n)>65536?65536:(pl-n));
        int got=unzReadCurrentFile(z,bytes+n,take);
        if(got<=0||(unsigned)got>take){r=FAR_INTEGRITY;break;}n+=(size_t)got;
    }
    if(unzCloseCurrentFile(z)!=UNZ_OK && r==FAR_OK)r=FAR_INTEGRITY;
    if(r!=FAR_OK)goto out;
    if(!parse(ctx,bytes,(uint32_t)pl,exe,sizeof(exe))||!memchr(exe,0,sizeof(exe))||
       !safe_name(exe,strlen(exe),0)||strchr(exe,'/')){r=FAR_INVALID_INFO;goto out;}
    int n=snprintf(target,sizeof(target),"Payload/%s/%s",layout.root,exe);
    if(n<=0||(size_t)n>=sizeof(target)){r=FAR_INVALID_PATH;goto out;}
    unsigned matches=0;entries=0;
    rc=unzGoToFirstFile2(z,&m,name,sizeof(name),NULL,0,NULL,0);
    for(;rc==UNZ_OK;rc=unzGoToNextFile2(z,&m,name,sizeof(name),NULL,0,NULL,0)){
        if(stop && stop(ctx,0,0)){r=FAR_CANCELLED;goto out;}
        if(++entries>g.number_entry){r=FAR_INVALID_ARCHIVE;goto out;}
        int kind,shape;size_t len=0;
        if((r=classify(&m,name,&kind,&len))!=FAR_OK||(r=map_layout(name,&len,kind,&shape))!=FAR_OK)goto out;
        if(!strcmp(name,target)){
            if(++matches>1||kind!=S_IFREG||!m.uncompressed_size){r=FAR_INVALID_INFO;goto out;}
        }
    }
    r=rc==UNZ_END_OF_LIST_OF_FILE && entries==g.number_entry && matches==1 ? FAR_OK:FAR_INVALID_INFO;
out: free(bytes);unzClose(z);return r;
}
