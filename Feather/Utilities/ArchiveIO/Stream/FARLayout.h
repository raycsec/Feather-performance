/* Root lookup uses only the ZIP directory. It does not enumerate Files or
   choose the first nested .app, Watch app or extension. */
struct FARLayout {
    char root[NAME_MAX+1];
    unsigned shapes;
    int info, nestedHint;
};
static FARResult map_layout(char *name,size_t *len,int kind,int *shape) {
    *shape=0;
    if (!strncmp(name,"Payload/",8) || !strcmp(name,"Payload")) {
        *shape=1;
        if (!strcmp(name,"Payload")) {
            if(kind!=S_IFDIR)return FAR_LAYOUT;
            memcpy(name,"Payload/",9);*len=8;
        }
        if (!strcmp(name,"Payload/.DS_Store") && kind==S_IFREG) {name[0]=0;*len=0;}
        return FAR_OK;
    }
    char *slash=strchr(name,'/');size_t first=slash?(size_t)(slash-name):*len;
    if(first>4 && !memcmp(name+first-4,".app",4)){
        if(*len+8>=FAR_PATH)return FAR_INVALID_PATH;
        memmove(name+8,name,*len+1);memcpy(name,"Payload/",8);*len+=8;*shape=2;
    }
    return FAR_OK;
}
static FARResult inspect_layout(struct FARLayout *s,const char *name,size_t n,int kind,const unz_file_info64 *m,int shape) {
    s->shapes|=(unsigned)shape;
    if(s->shapes==3)return FAR_LAYOUT;
    if(strncmp(name,"Payload/",8)) {
        if(strstr(name,"/Payload/")||strstr(name,".app/Info.plist"))s->nestedHint=1;
        return FAR_OK;
    }
    if(n==8)return kind==S_IFDIR?FAR_OK:FAR_LAYOUT;
    const char *app=name+8,*slash=strchr(app,'/');
    size_t appLen=slash?(size_t)(slash-app):strlen(app);
    if(appLen<=4 || memcmp(app+appLen-4,".app",4) || (!slash && kind!=S_IFDIR))return FAR_LAYOUT;
    if(!s->root[0]){memcpy(s->root,app,appLen);s->root[appLen]=0;}
    if(strlen(s->root)!=appLen || memcmp(s->root,app,appLen))return FAR_MULTIPLE_APPS;
    if(slash && !strcmp(slash+1,"Info.plist")){
        if(s->info)return FAR_INVALID_PATH;
        if(kind!=S_IFREG || !m->uncompressed_size || m->uncompressed_size>4u*1024u*1024u)return FAR_INVALID_INFO;
        s->info=1;
    }
    return FAR_OK;
}
static FARResult finish_layout(const struct FARLayout *s) {
    if(!s->root[0])return s->nestedHint?FAR_LAYOUT:FAR_NO_APP;
    return s->info?FAR_OK:FAR_MISSING_INFO;
}
