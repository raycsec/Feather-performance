#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include "FeatherPreviewFiles.h"
#include <errno.h>
#include <dirent.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/sha.h>
#include <linux/fs.h>
#endif

static bool leaf(const char *s) {
    return s && *s && strcmp(s,".") && strcmp(s,"..") && !strchr(s,'/');
}
static const int dirs = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;

int fpc_directory(const char *root, const char *relative, int create) {
    if (!root || !relative) return -1;
    int d = open(root, dirs);
    if (!*relative) return d;
    char *copy = strdup(relative), *cursor = copy, *p;
    if (!copy) { if (d>=0) close(d); return -1; }
    while (d >= 0 && (p=strsep(&cursor,"/"))) {
        if (!leaf(p)) { close(d); d=-1; break; }
        if (create && mkdirat(d,p,0700) && errno != EEXIST) { close(d); d=-1; break; }
        int next = openat(d,p,dirs);
        close(d); d=next;
    }
    free(copy);
    return d;
}

uint8_t *fpc_read(int d, const char *name, size_t max, size_t *length) {
    *length=0;
    if (!leaf(name)) return NULL;
    int fd = openat(d,name,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd<0) return NULL;
    struct stat st;
    uint8_t *bytes=NULL;
    if (!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_nlink == 1 &&
        st.st_size > 0 && (uint64_t)st.st_size <= max) {
        size_t count=(size_t)st.st_size, done=0;
        bytes=malloc(count);
        while (bytes && done<count) {
            ssize_t n=read(fd,bytes+done,count-done);
            if (n<0 && errno==EINTR) continue;
            if (n<=0) break;
            done+=(size_t)n;
        }
        uint8_t extra;
        if (!bytes || done!=count || read(fd,&extra,1)!=0) { free(bytes); bytes=NULL; }
        else *length=count;
    }
    close(fd);
    return bytes;
}

int fpc_usage(int d, const char *name, uint64_t *logical, uint64_t *allocated) {
    struct stat st;
    if (!leaf(name) || fstatat(d,name,&st,AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode) ||
        st.st_nlink != 1 || st.st_size < 0) return -1;
    *logical=(uint64_t)st.st_size; *allocated=(uint64_t)st.st_blocks*512;
    return 0;
}

int fpc_totals(int directory,uint64_t *files,uint64_t *logical,uint64_t *allocated) {
    int copy=openat(directory,".",dirs);
    if (copy<0) return errno;
    DIR *d=fdopendir(copy);
    if (!d) { int e=errno; close(copy); return e; }
    struct dirent *entry;
    uint64_t n=0,l=0,a=0;
    while ((entry=readdir(d))) {
        uint64_t size,blocks;
        if (!fpc_usage(directory,entry->d_name,&size,&blocks)) { n++; l+=size; a+=blocks; }
    }
    closedir(d);
    *files=n; *logical=l; *allocated=a;
    return 0;
}

void fpc_digest(const uint8_t *bytes, size_t size, char hex[65]) {
    uint8_t digest[32]; static const char chars[]="0123456789abcdef";
#ifdef __APPLE__
    // Only bounded thumbnail data / short render keys are accepted.
    if (size>UINT32_MAX) { hex[0]=0; return; }
    CC_SHA256(bytes,(CC_LONG)size,digest);
#else
    SHA256(bytes,size,digest);
#endif
    for (int i=0;i<32;i++) { hex[2*i]=chars[digest[i]>>4]; hex[2*i+1]=chars[digest[i]&15]; }
    hex[64]=0;
}

int fpc_move_exclusive(int from,const char *src,int to,const char *dst) {
    if (!leaf(src) || !leaf(dst)) return EINVAL;
#ifdef __APPLE__
    if (!renameatx_np(from,src,to,dst,RENAME_EXCL)) return 0;
#else
    if (!renameat2(from,src,to,dst,RENAME_NOREPLACE)) return 0;
#endif
    return errno;
}

int fpc_reclaim_measured(int pool,int quarantine,int recovered,const char *name,
                const char *expected,const char *restore_name,uint64_t *removed) {
    *removed=0;
    if (pool<0 || quarantine<0 || recovered<0 || !leaf(name) || !leaf(restore_name) ||
        !expected || strlen(expected)!=64) return EINVAL;
    struct stat st;
    if (fstatat(quarantine,name,&st,AT_SYMLINK_NOFOLLOW)) {
        if (errno!=ENOENT) return errno;
        // No public pointer is ever passed to unlink. A racing external
        // replacement becomes the captured object, then is independently checked.
        int rc=fpc_move_exclusive(pool,name,quarantine,name);
        if (rc==ENOENT) return 0;
        if (rc) return rc;
    }
    size_t n;
    uint8_t *bytes=fpc_read(quarantine,name,1024*1024,&n);
    bool exact=false;
    if (bytes) { char hex[65]; fpc_digest(bytes,n,hex); exact=!strcmp(hex,expected); free(bytes); }
    if (exact) {
        uint64_t size,blocks;
        if (fpc_usage(quarantine,name,&size,&blocks)) return EIO;
        if (unlinkat(quarantine,name,0)) return errno;
        *removed=blocks;
        return 0;
    }
    // Unexpected contents, directory, hardlink, symbolic link or unreadable
    // file belong to the user. Restore without clobbering any newer occupant.
    int rc=fpc_move_exclusive(quarantine,name,pool,name);
    if (rc==EEXIST) rc=fpc_move_exclusive(quarantine,name,recovered,restore_name);
    return rc;
}

int fpc_reclaim(int pool,int quarantine,int recovered,const char *name,
                const char *expected,const char *restore_name) {
    uint64_t ignored;
    return fpc_reclaim_measured(pool,quarantine,recovered,name,expected,restore_name,&ignored);
}

static int literal_path(const char *url,size_t *repo_end) {
    static const char prefix[]="https://raw.githubusercontent.com/";
    if (!url || strncmp(url,prefix,sizeof(prefix)-1) || strnlen(url,1025)>1024) return 0;
    const char *start=url+sizeof(prefix)-1,*p=start;
    int components=0;
    for (;;++p) {
        unsigned char c=(unsigned char)*p;
        if (c=='/' || c==0) {
            if (start==p || p-start>200 || *start=='.') return 0;
            if (++components==2) *repo_end=(size_t)(p-url);
            if (!c) return components>=4;
            start=p+1;
        } else if (!((c>='A'&&c<='Z')||(c>='a'&&c<='z')||(c>='0'&&c<='9')||
                     c=='-'||c=='_'||c=='.')) return 0;
    }
}
int fpc_public_icon_pair(const char *source,const char *icon) {
    size_t a=0,b=0;
    if (!literal_path(source,&a) || !literal_path(icon,&b) || a!=b || memcmp(source,icon,a)) return 0;
    const char *s=strrchr(source,'.'), *i=strrchr(icon,'.');
    return s && !strcmp(s,".json") && i && (!strcmp(i,".png") || !strcmp(i,".jpg") || !strcmp(i,".jpeg"));
}

int fpc_same_directory(int first,int live) {
    struct stat a,b;
    return first>=0 && live>=0 && !fstat(first,&a) && !fstat(live,&b) &&
           S_ISDIR(a.st_mode) && S_ISDIR(b.st_mode) && a.st_dev==b.st_dev && a.st_ino==b.st_ino;
}
