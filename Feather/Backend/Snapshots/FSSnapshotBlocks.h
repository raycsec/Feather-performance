// Implementation detail, included only by FeatherSnapshot.c. Matching samples
// are only hints; the candidate must pass its own SHA and exact byte comparison.
static int anchor(const Byte *p,size_t n,int i,char name[65]){
    size_t off=i?4096:128;if(n<off+64)return 0;Byte h[32];sha(p+off,64,h);hex(h,name);return 1;
}
static int candidate(Job *j,const Byte *p,size_t n,int which,Byte key[32],size_t *bn){
    char hint[65],name[66];if(!anchor(p,n,which,hint))return 0;
    ssize_t k=readlinkat(j->hints,hint,name,65);if(k!=64)return 0;name[k]=0;
    if(!unhex(name,key))return 0;
    int dir=shard(j,key,0);struct stat s;
    if(dir<0||fstatat(dir,name,&s,AT_SYMLINK_NOFOLLOW))return 0;
    return load_obj(j,key,j->base,bn);
}
typedef struct {uint32_t off,len;int equal;} Span;
static int segment(Job *j,Byte key[32],uint64_t off,uint64_t n){return raw(j,key,32)&&u64(j,&off)&&u64(j,&n);}
static int single(Job *j,Byte key[32],size_t n){uint64_t one=1;return u64(j,&one)&&segment(j,key,0,n);}
// Find the *exact* end of a run. Bulk memcmp handles long unchanged
// regions without a branch per byte. Never sample or round a run boundary.
static size_t run_end(const Byte *a,const Byte *b,size_t n,size_t bn,size_t i,int equal){
    size_t end=n<bn?n:bn;
    if(equal){
        i++; // Caller already compared the first byte.
        while(end-i>=64&&!memcmp(a+i,b+i,64))i+=64;
        while(i<end&&a[i]==b[i])i++;
        return i;
    }
    while(++i<end)if(a[i]==b[i])return i;
    return n; // Everything beyond the base is a literal.
}
// Dense signature blobs can contain hundreds of incidental matching bytes.
// Keep exact changed literals; encode alternating equality-run lengths instead
// of exploding each run into a separate 48-byte extent record.
static int save_dense(Job *j,size_t n,Byte bk[32],size_t bn){
    uint64_t c=MAXSPAN+1,used=0;Byte start=j->original[0]==j->base[0];size_t i=0,literals=0;
    while(i<n){size_t begin=i;int eq=i<bn&&j->original[i]==j->base[i];
        i=run_end(j->original,j->base,n,bn,i,eq);
        size_t run=i-begin;
        if(!eq){memcpy(j->patch+literals,j->original+begin,run);literals+=run;}
        do{if(used>=sizeof(j->recipe))return 0;
            Byte low=(Byte)(run&127);run>>=7;j->recipe[used++]=low|(run?128:0);
        }while(run);
    }
    if(!literals||used+literals+81>=n)return 0;
    Byte dk[32];sha(j->patch,literals,dk);
    return reference(j,bk,1)&&put(j,j->patch,literals,dk)&&u64(j,&c)&&raw(j,bk,32)&&raw(j,dk,32)&&
        raw(j,&start,1)&&u64(j,&used)&&raw(j,j->recipe,(size_t)used);
}
static int restore_dense(Job *j,size_t n){
    Byte bk[32],dk[32],eq=0;uint64_t used=0;
    if(!raw(j,bk,32)||!raw(j,dk,32)||!raw(j,&eq,1)||eq>1||!u64(j,&used)||!used||used>sizeof(j->recipe)||
        !raw(j,j->recipe,(size_t)used)||(!j->catalog_add&&(!reference(j,bk,0)||!reference(j,dk,0))))return fail(j,EBADMSG);
    size_t bn=BLOCK,dn=BLOCK;
    if(j->op!=FS_GC){
        j->base_cache.n=0;
        if(!load_obj(j,bk,j->base,&bn)||!load_obj(j,dk,j->patch,&dn))return 0;
    }
    size_t i=0,lit=0,pos=0;
    while(i<used){
        unsigned shift=0;uint32_t run=0;Byte byte;
        do{if(i>=used||shift>21)return fail(j,EBADMSG);byte=j->recipe[i++];run|=(uint32_t)(byte&127)<<shift;shift+=7;}while(byte&128);
        if(!run||run>n-pos)return fail(j,EBADMSG);
        if(eq){if(pos+run>bn)return fail(j,EBADMSG);if(j->op!=FS_GC)memcpy(j->original+pos,j->base+pos,run);}
        else{if(lit+run>dn)return fail(j,EBADMSG);if(j->op!=FS_GC)memcpy(j->original+pos,j->patch+lit,run);lit+=run;}
        pos+=run;eq=!eq;
    }
    return (pos==n&&(j->op==FS_GC||lit==dn))||fail(j,EBADMSG);
}
static int save_block(Job *j,size_t n,const Hash *first_prefix){
    Byte key[32];char name[65];
    // The private decoded buffer was already proven against this digest.
    // Repetitive spans (empty pages, assets) do not need the same block hash
    // again after exact full-byte comparison. put() still checks the current
    // canonical inode/generation and its complete bytes before reuse.
    // Only the first complete block of a multi-block file shares the same
    // input prefix as its running full-file hash. Finalize a VALUE copy of
    // the backend's plain SHA256_CTX / CC_SHA256_CTX. The live context is
    // untouched and later covers the complete file. No externally supplied
    // digest or length can opt a block into this path.
    if(first_prefix){Hash snapshot=*first_prefix;hend(&snapshot,key);}
    else if(j->base_cache.n==n&&!memcmp(j->original,j->base,n))memcpy(key,j->base_cache.key,sizeof(key));
    else sha(j->original,n,key);
    memcpy(j->written_block_sha,key,32);hex(key,name);int dir=shard(j,key,1);if(dir<0)return fail(j,errno);
    struct stat s;if(!fstatat(dir,name,&s,AT_SYMLINK_NOFOLLOW))return put(j,j->original,n,key)&&single(j,key,n);
    if(errno!=ENOENT)return fail(j,errno);
    for(int w=0;w<2&&!j->err;w++){
        Byte bk[32],dk[32];size_t bn=0;
        if(!candidate(j,j->original,n,w,bk,&bn))continue;
        Span spans[MAXSPAN];unsigned count=0;size_t changed=0,i=0;
        while(i<n&&count<MAXSPAN){
            int equal=i<bn&&j->original[i]==j->base[i];size_t start=i;
            i=run_end(j->original,j->base,n,bn,i,equal);
            spans[count++]=(Span){(uint32_t)(equal?start:changed),(uint32_t)(i-start),equal};
            if(!equal){memcpy(j->patch+changed,j->original+start,i-start);changed+=i-start;}
        }
        if(i<n){if(save_dense(j,n,bk,bn))return 1;continue;}
        if(!count||changed+count*48>=n)continue;
        if(!reference(j,bk,1))return 0;
        if(changed){sha(j->patch,changed,dk);if(!put(j,j->patch,changed,dk))return 0;}
        uint64_t c=count;if(!u64(j,&c))return 0;
        for(unsigned k=0;k<count;k++)if(!segment(j,spans[k].equal?bk:dk,spans[k].off,spans[k].len))return 0;
        return 1;
    }
    if(j->err||!put(j,j->original,n,key))return 0;
    for(int w=0;w<2;w++){char hint[65];if(anchor(j->original,n,w,hint)&&symlinkat(name,j->hints,hint)&&errno!=EEXIST)break; // optional accelerator; verified CAS is complete
    }
    return single(j,key,n);
}
// whole_sha (when requested) describes the restored bytes only if they
// exactly cover one complete canonical object verified by load_cached.
static int restore_block(Job *j,size_t k,const Byte **whole_sha){
    if(whole_sha)*whole_sha=NULL;
    uint64_t c=0;size_t done=0;if(!u64(j,&c)||!c)return fail(j,EBADMSG);
    if(c==MAXSPAN+1)return restore_dense(j,k);
    if(c>MAXSPAN)return fail(j,EBADMSG);
    // Ordinary delta recipes alternate the same base and packed literals.
    // Keep the first key in base, and other keys in the existing patch scratch.
    // Its cache marker expires at block end (patch has other writers elsewhere).
    VerifiedObject second={0};
    for(uint64_t i=0;i<c;i++){Byte key[32];uint64_t off=0,len=0;
        if(!raw(j,key,32)||!u64(j,&off)||!u64(j,&len)||!len||len>k-done||off>BLOCK-len||(!j->catalog_add&&!reference(j,key,0)))return fail(j,EBADMSG);
        if(j->op!=FS_GC){
            int alternate=i&&memcmp(key,j->base_cache.key,32);
            Byte *src=alternate?j->patch:j->base;
            VerifiedObject *cache=alternate?&second:&j->base_cache;
            size_t n;if(!load_cached(j,key,src,&n,cache))return 0;
            if(off+len>n)return fail(j,EBADMSG);
            memcpy(j->original+done,src+off,(size_t)len);
            if(whole_sha&&c==1&&!off&&len==n)*whole_sha=j->base_cache.key;}
        done+=(size_t)len;
    }return done==k||fail(j,EBADMSG);
}
