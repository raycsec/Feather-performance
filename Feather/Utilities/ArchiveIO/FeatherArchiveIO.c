#include "FARCompressionPolicy.h"
/* Streaming extraction into a disposable private workspace. The Zip 2.1.2
   SPM product already links this exact MiniZip implementation. */
#ifndef __APPLE__
#define _FILE_OFFSET_BITS 64
#define _GNU_SOURCE
#endif
#include "FeatherArchiveIO.h"
#include "../../../ThirdPartyNotices/ArchiveIOMiniZip/unzip.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef __APPLE__
#include <sys/mount.h>
#include <sys/param.h>
#else
#include <sys/statvfs.h>
#endif
#include <unistd.h>

#define FAR_BLOCK (256u * 1024u)
#define FAR_ENTRIES 1000000u
#define FAR_DEPTH 128u
#define FAR_PATH 4096u
/* Constant zero page used to avoid physically writing large all-zero runs. */
static const unsigned char zeros[FAR_BLOCK];

static int safe_name(const char *s, size_t len, int trailingSlash) {
    if (len == 0 || len >= FAR_PATH || s[0] == '/' || memchr(s, '\0', len)) return 0;
    size_t start = 0;
    unsigned depth = 0;
    for (size_t i = 0; i <= len; ++i) {
        if (i != len && s[i] != '/') {
            if ((unsigned char)s[i] < 32 || s[i] == '\\' || s[i] == ':') return 0;
            continue;
        }
        size_t n = i - start;
        if (n == 0) return i == len && trailingSlash && i != 0;
        if (++depth > FAR_DEPTH || n > NAME_MAX || (n == 1 && s[start] == '.') ||
            (n == 2 && s[start] == '.' && s[start + 1] == '.')) return 0;
        start = i + 1;
    }
    return 1;
}

static FARResult sys_error(void) {
    return (errno == ENOSPC || errno == EDQUOT) ? FAR_DISK_SPACE : FAR_IO;
}

static int empty_dir(int fd) {
    int copy = dup(fd);
    if (copy == -1) return 0;
    DIR *d = fdopendir(copy);
    if (!d) { close(copy); return 0; }
    int empty = 1;
    struct dirent *entry;
    errno = 0;
    while ((entry = readdir(d)) != NULL) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        empty = 0;
        break;
    }
    if (errno) empty = 0;
    closedir(d);
    return empty;
}

static int remaining_space(int fd, uint64_t *freeBytes) {
#ifdef __APPLE__
    struct statfs v;
    if (fstatfs(fd, &v)) return 0;
    uint64_t count = v.f_bavail, size = v.f_bsize;
#else
    struct statvfs v;
    if (fstatvfs(fd, &v)) return 0;
    uint64_t count = v.f_bavail, size = v.f_frsize;
#endif
    if (!size) return 0;
    *freeBytes = count > UINT64_MAX / size ? UINT64_MAX : count * size;
    return 1;
}

/* Each component is visited using a directory descriptor. Neither absolute
   paths nor archive-created symlinks can redirect subsequent writes. */
static int open_parent(int root, char *path, char **leaf) {
    int dir = dup(root);
    if (dir == -1) return -1;
    char *part = path, *slash;
    while ((slash = strchr(part, '/')) != NULL) {
        *slash = '\0';
        if (mkdirat(dir, part, 0755) != 0 && errno != EEXIST) {
            int error = errno; close(dir); errno = error; return -1;
        }
        int next = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        int error = errno;
        close(dir);
        if (next == -1) { errno = error; return -1; }
        dir = next;
        part = slash + 1;
    }
    *leaf = part;
    return dir;
}

static int write_all(int fd, const unsigned char *p, size_t n) {
    if (n >= (64u << 10) && n <= FAR_BLOCK && p[0] == 0 && p[n - 1] == 0 && memcmp(p, zeros, n) == 0) {
        return lseek(fd, (off_t)n, SEEK_CUR) != (off_t)-1;
    }
    while (n) {
        ssize_t written = write(fd, p, n);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return 0;
        p += written;
        n -= (size_t)written;
    }
    return 1;
}

/* For input, permit only the selected archive file, never companion disks. */
static voidpf ZCALLBACK no_other_disk(voidpf opaque, voidpf stream, int disk, int mode) {
    (void)opaque; (void)stream; (void)disk; (void)mode;
    return NULL;
}

static int classify(const unz_file_info64 *m, char *name, int *kind, size_t *len) {
    if (m->size_filename == 0 || m->size_filename >= FAR_PATH) return FAR_INVALID_PATH;
    *len = (size_t)m->size_filename;
    /* ZIP tools sometimes prefix each relative name with "./". Only a
       leading dot component is normalized; embedded/traversing paths fail. */
    size_t skip=0;
    while(*len-skip>=2 && name[skip]=='.' && name[skip+1]=='/')skip+=2;
    if(skip && skip==*len){
        const unsigned type=((unsigned)(m->external_fa>>16))&S_IFMT;
        if((type && type!=S_IFDIR) || m->uncompressed_size || m->crc)return FAR_INVALID_PATH;
        if(m->disk_num_start || (m->flag&(1u|64u)) || (m->compression_method && m->compression_method!=Z_DEFLATED))return FAR_UNSUPPORTED;
        name[0]=0;*len=0;*kind=S_IFDIR;return FAR_OK;
    }
    if(skip){*len-=skip;memmove(name,name+skip,*len);}
    if (!safe_name(name, *len, 1)) return FAR_INVALID_PATH;
    name[*len] = '\0';
    if (m->disk_num_start != 0 || (m->flag & (1u | 64u)) ||
        (m->compression_method != 0 && m->compression_method != Z_DEFLATED))
        return FAR_UNSUPPORTED;
    unsigned mode = (unsigned)(m->external_fa >> 16);
    unsigned type = mode & S_IFMT;
    if (type && type != S_IFREG && type != S_IFDIR && type != S_IFLNK)
        return FAR_UNSUPPORTED;
    int slash = name[*len - 1] == '/';
    if (slash && (type == S_IFREG || type == S_IFLNK)) return FAR_INVALID_PATH;
    *kind = slash || type == S_IFDIR ? S_IFDIR : (type == S_IFLNK ? S_IFLNK : S_IFREG);
    if ((*kind == S_IFDIR && m->uncompressed_size != 0) ||
        (*kind == S_IFLNK && (m->uncompressed_size == 0 || m->uncompressed_size >= FAR_PATH)))
        return FAR_INVALID_PATH;
    return FAR_OK;
}

#include <pthread.h>
#include <time.h>
static int unchanged(struct stat a, struct stat b);
struct FARPool {
    int root;
    uint64_t total, done, reserve, checkAt, ticks, bytes[2];
    unsigned width, block;
    FARResult error;
    pthread_mutex_t lock;
    FARProgress progress;
    void *context;
};
struct FARLane { struct FARPool *pool; unzFile zip; unsigned id; uint64_t count; };
static pthread_mutex_t workersLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t workersAvailable = PTHREAD_COND_INITIALIZER;
static unsigned occupied;

static unsigned acquire_workers(unsigned wanted, struct FARPool *p) {
    pthread_mutex_lock(&workersLock);
    while (occupied >= 2) {
        pthread_mutex_unlock(&workersLock);
        if (p->progress && p->progress(p->context, 0, p->total)) return 0;
        struct timespec t;
        if (clock_gettime(CLOCK_REALTIME, &t)) return 0;
        t.tv_nsec += 200000000;
        if (t.tv_nsec >= 1000000000) { ++t.tv_sec; t.tv_nsec -= 1000000000; }
        pthread_mutex_lock(&workersLock);
        if (occupied >= 2) pthread_cond_timedwait(&workersAvailable, &workersLock, &t);
    }
    unsigned n = wanted < 2-occupied ? wanted : 2-occupied;
    occupied += n; pthread_mutex_unlock(&workersLock); return n;
}
static void release_workers(unsigned n) {
    pthread_mutex_lock(&workersLock); occupied -= n;
    pthread_cond_broadcast(&workersAvailable); pthread_mutex_unlock(&workersLock);
}
#include "Identity/PinnedZipInput.h"
static unzFile open_source(const char *source, int fd) {
    zlib_filefunc64_def funcs;
    if (fd >= 0) {
        memset(&funcs,0,sizeof(funcs));
        funcs.zopen64_file=far_fd_open; funcs.zread_file=far_fd_read; funcs.zwrite_file=far_fd_write;
        funcs.ztell64_file=far_fd_tell; funcs.zseek64_file=far_fd_seek; funcs.zclose_file=far_fd_close;
        funcs.zerror_file=far_fd_error; funcs.zopendisk64_file=no_other_disk;
        return unzOpen2_64((const void *)((uintptr_t)fd + 1),&funcs);
    }
    fill_fopen64_filefunc(&funcs); funcs.zopendisk64_file=no_other_disk;
    return unzOpen2_64(source,&funcs);
}
static int source_stat(const char *source, int fd, struct stat *s) {
    return fd >= 0 ? fstat(fd,s) : stat(source,s);
}
/* C progress callbacks from multiple readers are serialized. Never race
   Swift observers and never report a regression or an invented percentage. */
static FARResult advance(struct FARLane *l, uint64_t n) {
    struct FARPool *p = l->pool;
    pthread_mutex_lock(&p->lock);
    if (p->error == FAR_OK) {
        if (n > p->total - p->done) p->error = FAR_INTEGRITY;
        else {
            p->done += n; p->bytes[l->id] += n;
            if (p->progress && p->progress(p->context,p->done,p->total)) p->error = FAR_CANCELLED;
            if (p->error == FAR_OK && (p->done >= p->checkAt || (++p->ticks % 512u) == 0)) {
                uint64_t freeBytes;
                if (!remaining_space(p->root,&freeBytes)) p->error = FAR_IO;
                else if (freeBytes < p->reserve) p->error = FAR_DISK_SPACE;
                p->checkAt = p->done + (16u << 20);
            }
        }
    }
    FARResult r = p->error; pthread_mutex_unlock(&p->lock); return r;
}
static FARResult extract_one(struct FARLane *lane, unz_file_info64 m, char *name, size_t len, int kind, unsigned char *buf) {
    FARResult result = FAR_OK;
    unzFile zip = lane->zip;
    int root = lane->pool->root;
    if (name[len - 1] == '/') name[--len] = '\0';
    char *leaf;
    int parent = open_parent(root, name, &leaf);
    if (parent < 0) return sys_error();
    if (kind == S_IFDIR) {
        if (mkdirat(parent, leaf, 0755) != 0 && errno != EEXIST) result = sys_error();
        else {
            int directory = openat(parent, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (directory < 0) result = FAR_INVALID_PATH;
            else close(directory);
        }
        close(parent);
        return result;
    }
    int out = -1;
    if (kind == S_IFREG) {
        out = openat(parent, leaf, O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_WRONLY, 0600);
        if (out < 0) { result = sys_error(); close(parent); return result; }
    }
    int opened = unzOpenCurrentFile(zip) == UNZ_OK;
    if (!opened) result = FAR_INVALID_ARCHIVE;
    uint64_t wrote = 0;
    char target[FAR_PATH];
    while (result == FAR_OK) {
        int n = unzReadCurrentFile(zip, buf, lane->pool->block);
        if (n == 0) break;
        if (n < 0 || (uint64_t)n > m.uncompressed_size - wrote) {
            result = FAR_INTEGRITY; break;
        }
        if (kind == S_IFLNK) memcpy(target + wrote, buf, (size_t)n);
        else if (!write_all(out, buf, (size_t)n)) { result = sys_error(); break; }
        wrote += (uint64_t)n;
        result = advance(lane,(uint64_t)n);
    }
    if (opened && unzCloseCurrentFile(zip) != UNZ_OK && result == FAR_OK) result = FAR_INTEGRITY;
    if (wrote != m.uncompressed_size && result == FAR_OK) result = FAR_INTEGRITY;
    if (result == FAR_OK && kind == S_IFLNK) {
        /* Relative downward-only targets; no "..", absolute, hidden NUL or device nodes. */
        if (!safe_name(target, (size_t)wrote, 0)) result = FAR_INVALID_PATH;
        else {
            target[wrote] = '\0';
            if (symlinkat(target, parent, leaf)) result = sys_error();
        }
    } else if (result == FAR_OK && kind == S_IFREG) {
        /* Preserve executable semantics; do not restore set-id/sticky bits. */
        mode_t mode = (mode_t)((m.external_fa >> 16) & 0777);
        if (ftruncate(out, (off_t)wrote) || fchmod(out, mode >= 0400 ? mode : 0644))
            result = sys_error();
    }
    if (out >= 0 && close(out) && result == FAR_OK) result = sys_error();
    close(parent);
    return result;
}
#include "Stream/FARLayout.h"
#include "Stream/FARDocumentProbe.h"
/* Readers walk the central directory independently. This avoids a per-entry
   pointer table; decoding and writes only happen once, on the chosen lane.
   Greedy byte balancing is deterministic even when lane speeds differ. */
static unsigned assign(uint64_t bytes, uint64_t nth, uint64_t load[2]) {
    unsigned lane = bytes ? (load[0] <= load[1] ? 0u : 1u) : (unsigned)(nth % 2);
    load[lane] += bytes;
    return lane;
}
static void *inflate_members(void *arg) {
    struct FARLane *l = arg;
    struct FARPool *p = l->pool;
    uint64_t ordinal = 0, load[2] = {0};
    unz_file_info64 m;
    char name[FAR_PATH];
    unsigned char *buf = malloc(p->block);
    FARResult result = buf ? FAR_OK : FAR_IO;
    int rc = unzGoToFirstFile2(l->zip,&m,name,sizeof(name),NULL,0,NULL,0);
    for (; rc == UNZ_OK && result == FAR_OK; rc=unzGoToNextFile2(l->zip,&m,name,sizeof(name),NULL,0,NULL,0)) {
        if (++ordinal > l->count) { result = FAR_INVALID_ARCHIVE; break; }
        result = advance(l,0);
        if (result != FAR_OK) break;
        int kind; size_t len;
        result = (FARResult)classify(&m,name,&kind,&len);
        int shape;
        if(result==FAR_OK)result=map_layout(name,&len,kind,&shape);
        if (result != FAR_OK || strncmp(name,"Payload/",8) || len == 8) continue;
        if (p->width == 2 && assign(m.uncompressed_size,ordinal,load) != l->id) continue;
        result = extract_one(l,m,name,len,kind,buf);
    }
    if (result == FAR_OK && (rc != UNZ_END_OF_LIST_OF_FILE || ordinal != l->count)) result=FAR_INVALID_ARCHIVE;
    pthread_mutex_lock(&p->lock);
    if (p->error == FAR_OK) p->error = result;
    pthread_mutex_unlock(&p->lock);
    free(buf);
    return NULL;
}
FARResult FARExtractIPAWithOptions(const char *source, const char *workspace, uint64_t maxBytes,
                                   uint64_t reserveBytes, unsigned maxWorkers, FARExtractionStats *stats,
                                   FARProgress progress, void *context) {
    return FARExtractIPAWithBudget(source,workspace,maxBytes,reserveBytes,maxWorkers,FAR_BLOCK,stats,progress,context);
}
static FARResult extract_source(const char *source,int fd, const char *workspace, uint64_t maxBytes,
                                  uint64_t reserveBytes, unsigned maxWorkers, unsigned chunkBytes,
                                  FARExtractionStats *stats, FARProgress progress, void *context) {
    if (chunkBytes != (64u << 10) && chunkBytes != FAR_BLOCK) return FAR_LIMIT;
    if (stats) memset(stats,0,sizeof(*stats));
    if ((!source && fd < 0) || !workspace) return FAR_IO;
    struct stat st;
    if (source_stat(source,fd,&st) || !S_ISREG(st.st_mode)) return FAR_IO;
    int root=open(workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if (root<0) return sys_error();
    if (!empty_dir(root)) { close(root); return FAR_IO; }
    unzFile zip=open_source(source,fd);
    if (!zip) { close(root); return FAR_INVALID_ARCHIVE; }
    struct FARPool pool={.block=chunkBytes,.root=root,.progress=progress,.context=context,.reserve=reserveBytes};
    if (pthread_mutex_init(&pool.lock,NULL)) { close(root);unzClose(zip);return FAR_IO; }
    FARResult result=FAR_INVALID_ARCHIVE;
    unz_global_info64 global;
    if (unzGetGlobalInfo64(zip,&global) != UNZ_OK || !global.number_entry || global.number_disk_with_CD) goto cleanup;
    if (global.number_entry > FAR_ENTRIES) {result=FAR_LIMIT;goto cleanup;}
    uint64_t total=0, entries=0, diskEstimate=0, load[2]={0};
    char name[FAR_PATH]; struct FARLayout layout={0};
    unz_file_info64 m;
    int rc=unzGoToFirstFile2(zip,&m,name,sizeof(name),NULL,0,NULL,0);
    for (; rc == UNZ_OK; rc=unzGoToNextFile2(zip,&m,name,sizeof(name),NULL,0,NULL,0)) {
        if (++entries > global.number_entry) { result=FAR_INVALID_ARCHIVE; goto cleanup; }
        if (progress && progress(context,0,0)) { result=FAR_CANCELLED; goto cleanup; }
        int kind;size_t len;
        result=(FARResult)classify(&m,name,&kind,&len);
        if (result!=FAR_OK) goto cleanup;
        int shape;
        result=map_layout(name,&len,kind,&shape);
        if(result==FAR_OK)result=inspect_layout(&layout,name,len,kind,&m,shape);
        if(result!=FAR_OK)goto cleanup;
        if(strncmp(name,"Payload/",8)||len==8)continue;
        if (m.uncompressed_size>(uint64_t)INT64_MAX-total) {result=FAR_LIMIT;goto cleanup;}
        total+=m.uncompressed_size;
        /* Tiny entries can consume a block plus directory metadata even when
           their declared logical size is zero. Physical reservations are
           conservative; the filesystem still has the final say. */
        uint64_t blocks = (m.uncompressed_size + 4095u) / 4096u;
        uint64_t memberEstimate = blocks * 4096u + 512u;
        if (diskEstimate > UINT64_MAX - memberEstimate) { result=FAR_LIMIT; goto cleanup; }
        diskEstimate += memberEstimate;
        if (maxBytes && total>maxBytes) {result=FAR_LIMIT;goto cleanup;}
        assign(m.uncompressed_size,entries,load);
    }
    if (rc!=UNZ_END_OF_LIST_OF_FILE || entries!=global.number_entry) {result=FAR_INVALID_ARCHIVE;goto cleanup;}
    result=finish_layout(&layout);if(result!=FAR_OK)goto cleanup;
    uint64_t freeBytes;
    if (!remaining_space(root,&freeBytes)) {result=FAR_IO;goto cleanup;}
    if (freeBytes<reserveBytes || diskEstimate>freeBytes-reserveBytes) {result=FAR_PREFLIGHT_SPACE;goto cleanup;}
    pool.total=total;
    if (progress && progress(context,0,total)) {result=FAR_CANCELLED;goto cleanup;}
    /* Single large DEFLATE streams are necessarily serial. Small imports and
       archives with one dominant member avoid paying for a second reader. */
    unsigned desired=(maxWorkers!=1 && total>=(16u<<20) && load[0]>=(4u<<20) && load[1]>=(4u<<20))?2u:1u;
    unsigned granted=acquire_workers(desired,&pool);
    if (!granted) {result=FAR_CANCELLED;goto cleanup;}
    struct FARLane lanes[2]={{&pool,zip,0,entries},{&pool,NULL,1,entries}};
    pthread_t thread;
    int started=0;
    pool.width=granted;
    if(granted==2){
        lanes[1].zip=open_source(source,fd);
        if(lanes[1].zip) started=pthread_create(&thread,NULL,inflate_members,&lanes[1])==0;
        if(!started) pool.width=1;
    }
    inflate_members(&lanes[0]);
    if(started) pthread_join(thread,NULL);
    if(lanes[1].zip) unzClose(lanes[1].zip);
    release_workers(granted);
    result=pool.error;
    struct stat end;
    if(result==FAR_OK && (pool.done!=total || source_stat(source,fd,&end) || !unchanged(st,end))) result=FAR_INTEGRITY;
    if(stats){stats->workerCount=pool.width;stats->workerBytes[0]=pool.bytes[0];stats->workerBytes[1]=pool.bytes[1];}
cleanup:
    pthread_mutex_destroy(&pool.lock);unzClose(zip);close(root);return result;
}
FARResult FARExtractIPAWithBudget(const char *source, const char *workspace, uint64_t maxBytes,
                                  uint64_t reserveBytes, unsigned maxWorkers, unsigned chunkBytes,
                                  FARExtractionStats *stats, FARProgress progress, void *context) {
    return extract_source(source,-1,workspace,maxBytes,reserveBytes,maxWorkers,chunkBytes,stats,progress,context);
}
FARResult FARExtractPinnedIPA(int fd, const char *workspace, uint64_t reserve, unsigned workers,
                              unsigned chunkBytes, FARProgress cb, void *context) {
    if(fd<0)return FAR_IO;
    return extract_source(NULL,fd,workspace,0,reserve,workers,chunkBytes,NULL,cb,context);
}
FARResult FARExtractIPA(const char *source,const char *workspace,uint64_t maxBytes,uint64_t reserveBytes,
                        FARProgress progress,void *context){
    return FARExtractIPAWithOptions(source,workspace,maxBytes,reserveBytes,2,NULL,progress,context);
}

#include "../../../ThirdPartyNotices/ArchiveIOMiniZip/zip.h"
#include <stdio.h>

struct Writer {
    uint64_t total, done, entries, scannedCount, meta, reserve, checkAt;
    int outputDir;
    char scratch[FAR_PATH + 2];
    int32_t compression;
    unsigned char *buffer;
    unsigned block;
    FARProgress progress;
    void *context;
    zipFile zip; /* NULL during the preflight. */
};

static int unchanged(struct stat a, struct stat b) {
    if (a.st_dev != b.st_dev || a.st_ino != b.st_ino || a.st_size != b.st_size ||
        a.st_mode != b.st_mode) return 0;
#ifdef __APPLE__
    return a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
           a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec;
#else
    return a.st_mtim.tv_sec == b.st_mtim.tv_sec && a.st_mtim.tv_nsec == b.st_mtim.tv_nsec;
#endif
}

static FARResult room(struct Writer *w, uint64_t extra) {
    uint64_t freeSpace;
    if (!remaining_space(w->outputDir, &freeSpace)) return FAR_IO;
    return freeSpace < w->reserve || freeSpace - w->reserve < extra ? FAR_DISK_SPACE : FAR_OK;
}

/* Relative names are validated before writing; a write never follows links in
   the source bundle, including between lstat and openat. A second pass keeps
   traversal memory bounded by depth. MiniZip's central records are capped at
   a conservative 64 MiB independently of logical payload size. */
static FARResult visit(struct Writer *w, int parent, const char *leaf, const char *entry,
                       unsigned depth, const struct stat *st) {
    size_t length = strlen(entry);
    if (++w->entries > FAR_ENTRIES || depth > FAR_DEPTH || length >= FAR_PATH) return FAR_LIMIT;
    if (!safe_name(entry, length, 0)) return FAR_INVALID_PATH;
    int isDir = S_ISDIR(st->st_mode), isLink = S_ISLNK(st->st_mode);
    if (!isDir && !isLink && !S_ISREG(st->st_mode)) return FAR_UNSUPPORTED;
    if (st->st_size < 0) return FAR_LIMIT;
    uint64_t size = isDir ? 0 : (uint64_t)st->st_size;
    if (isLink && (size == 0 || size >= FAR_PATH)) return FAR_INVALID_PATH;
    if (w->progress && w->progress(w->context, w->zip ? w->done : 0, w->zip ? w->total : 0))
        return FAR_CANCELLED;

    FARResult r = FAR_OK;
    int fd = -1;
    if (isDir || (!isLink && w->zip)) {
        fd = openat(parent, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (isDir ? O_DIRECTORY : 0));
        if (fd < 0) return sys_error();
        struct stat opened;
        if (fstat(fd, &opened) || !unchanged(*st, opened)) { close(fd); return FAR_INTEGRITY; }
    }
    char *target = w->scratch;
    if (isLink) {
        ssize_t n = readlinkat(parent, leaf, target, FAR_PATH);
        if (n < 0 || (uint64_t)n != size || !safe_name(target, (size_t)n, 0)) return FAR_INVALID_PATH;
    }
    if (!w->zip) {
        if (size > (uint64_t)INT64_MAX - w->total) { r = FAR_LIMIT; goto finish; }
        w->total += size;
        w->meta += length + 256;
        if (w->meta > 64u * 1024u * 1024u) { r = FAR_LIMIT; goto finish; }
    } else {
        if (w->entries > w->scannedCount || size > w->total - w->done) { r = FAR_INTEGRITY; goto finish; }
        char *dirname = w->scratch;
        const char *zipname = entry;
        if (isDir) { memcpy(dirname, entry, length); dirname[length] = '/'; dirname[length+1] = 0; zipname = dirname; }
        zip_fileinfo meta;
        memset(&meta, 0, sizeof(meta));
        /* A fixed DOS timestamp makes exports stable across staging-time changes. */
        meta.dosDate = (1u << 21) | (1u << 16); /* 1980-01-01 */
        meta.external_fa = ((uLong)(st->st_mode & (S_IFMT | 0777)) << 16) | (isDir ? 0x10u : 0u);
        int selected = w->compression;
        if (selected == -2 && !isDir && !isLink) {
            unsigned char head[16]; ssize_t n;
            do { n = pread(fd,head,sizeof head,0); } while (n < 0 && errno == EINTR);
            if(n<0) {r=sys_error();goto finish;}
            selected = far_adaptive_level(head,(size_t)n);
        }
        int method = isDir || isLink || selected == 0 ? 0 : Z_DEFLATED;
        /* Deflate worst-case expansion can cross 4 GiB just below UINT32_MAX.
           Reserve the local Zip64 header conservatively for such entries. */
        int zip64 = size >= UINT32_MAX || (method && size >= UINT32_MAX - 8u * 1024u * 1024u);
        if (zipOpenNewFileInZip4_64(w->zip, zipname, &meta, NULL, 0, NULL, 0, NULL,
                                    method, method ? selected : 0, 0, -MAX_WBITS, DEF_MEM_LEVEL,
                                    Z_DEFAULT_STRATEGY, NULL, 0, (3u << 8) | 45, 1u << 11, zip64) != ZIP_OK) {
            r = FAR_IO; goto finish;
        }
        if (isLink) {
            if (zipWriteInFileInZip(w->zip, target, (unsigned)size) != ZIP_OK) r = FAR_IO;
            else w->done += size;
        } else if (!isDir) {
            uint64_t readBytes = 0;
            for (;;) {
                ssize_t n = read(fd, w->buffer, w->block);
                if (n < 0 && errno == EINTR) continue;
                if (n < 0) { r = sys_error(); break; }
                if (n == 0) break;
                if ((uint64_t)n > size - readBytes) { r = FAR_INTEGRITY; break; }
                if (zipWriteInFileInZip(w->zip, w->buffer, (unsigned)n) != ZIP_OK) { r = sys_error(); break; }
                readBytes += (uint64_t)n;
                w->done += (uint64_t)n;
                if (w->progress && w->progress(w->context, w->done, w->total)) { r = FAR_CANCELLED; break; }
                if (w->done >= w->checkAt) {
                    r = room(w, 0);
                    w->checkAt = w->done + 16u * 1024u * 1024u;
                    if (r != FAR_OK) break;
                }
            }
            struct stat end;
            if (r == FAR_OK && (readBytes != size || fstat(fd, &end) || !unchanged(*st, end))) r = FAR_INTEGRITY;
        }
        if (zipCloseFileInZip(w->zip) != ZIP_OK && r == FAR_OK) r = FAR_IO;
        if (r != FAR_OK) goto finish;
    }

    if (isDir) {
        /* fdopendir takes ownership. Each visit opens its own file descriptor. */
        DIR *dir = fdopendir(fd);
        if (!dir) { r = sys_error(); goto finish; }
        fd = -1;
        for (;;) {
            errno = 0;
            struct dirent *e = readdir(dir);
            if (!e) { if (errno) r = sys_error(); break; }
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            size_t n = strlen(e->d_name);
            if (length + 1 + n >= FAR_PATH || !safe_name(e->d_name, n, 0)) { r = FAR_INVALID_PATH; break; }
            char *child = malloc(length + n + 2);
            if (!child) { r = FAR_IO; break; }
            memcpy(child, entry, length);
            child[length] = '/';
            memcpy(child + length + 1, e->d_name, n + 1);
            struct stat childStat;
            if (fstatat(dirfd(dir), e->d_name, &childStat, AT_SYMLINK_NOFOLLOW)) r = sys_error();
            else r = visit(w, dirfd(dir), e->d_name, child, depth + 1, &childStat);
            free(child);
            if (r != FAR_OK) break;
        }
        struct stat endDir;
        if (r == FAR_OK && (fstat(dirfd(dir), &endDir) || !unchanged(*st, endDir))) r = FAR_INTEGRITY;
        closedir(dir);
    }
finish:
    if (fd >= 0) close(fd);
    return r;
}

/* Reject putting the output inside the input bundle even via path aliases. */
static int outside_bundle(int directory, int appfd, const struct stat *app) {
#ifdef __APPLE__
    /* On iOS the app need not have read access to its container's parent.
       F_GETPATH resolves the already-open vnode without enumerating any
       ancestor or requesting broader file-provider access. */
    char bundlePath[MAXPATHLEN], directoryPath[MAXPATHLEN];
    if (fcntl(appfd, F_GETPATH, bundlePath) == 0 && fcntl(directory, F_GETPATH, directoryPath) == 0) {
        size_t n = strlen(bundlePath);
        return strncmp(bundlePath, directoryPath, n) != 0 || (directoryPath[n] != 0 && directoryPath[n] != '/');
    }
#else
    (void)appfd;
#endif
    int d = dup(directory);
    if (d < 0) return 0;
    int outside = 0;
    for (int i = 0; i < 512; ++i) {
        struct stat a, b;
        if (fstat(d, &a) || (a.st_ino == app->st_ino && a.st_dev == app->st_dev)) break;
        int up = openat(d, "..", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (up < 0) break;
        if (fstat(up, &b)) { close(up); break; }
        close(d); d = up;
        if (a.st_dev == b.st_dev && a.st_ino == b.st_ino) { outside = 1; break; }
    }
    close(d);
    return outside;
}

FARResult FARWriteIPA(const char *app, const char *dest, int32_t compression,
                      uint64_t reserveBytes, FARProgress progress, void *context) {
    return FARWriteIPAWithBudget(app,dest,compression,reserveBytes,FAR_BLOCK,progress,context);
}
FARResult FARWriteIPAWithBudget(const char *app, const char *dest, int32_t compression,
                                uint64_t reserveBytes, unsigned chunkBytes, FARProgress progress, void *context) {
    if (chunkBytes != (64u << 10) && chunkBytes != FAR_BLOCK) return FAR_LIMIT;
    if (!app || !dest || compression < -2 || compression > 9 ||
        strlen(app) >= FAR_PATH || strlen(dest) >= FAR_PATH) return FAR_IO;
    char normalApp[FAR_PATH];
    size_t alen = strlen(app);
    while (alen > 1 && app[alen - 1] == '/') --alen;
    memcpy(normalApp, app, alen); normalApp[alen] = 0; app = normalApp;
    const char *appName = strrchr(app, '/'), *base = strrchr(dest, '/');
    if (!appName || !base || !base[1] || strlen(++appName) <= 4 ||
        !safe_name(appName, strlen(appName), 0) || strcmp(appName + strlen(appName)-4, ".app"))
        return FAR_NO_APP;
    struct stat st, info;
    if (lstat(app, &st) || !S_ISDIR(st.st_mode)) return FAR_NO_APP;
    int root = open(app, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (root < 0) return FAR_IO;
    if (fstatat(root, "Info.plist", &info, AT_SYMLINK_NOFOLLOW) || !S_ISREG(info.st_mode)) {
        close(root); return FAR_NO_APP;
    }
    char rootName[NAME_MAX + 10], destDir[FAR_PATH], part[FAR_PATH];
    snprintf(rootName, sizeof(rootName), "Payload/%s", appName);
    size_t dl = (size_t)(base - dest);
    if (dl == 0) dl = 1;
    memcpy(destDir, dest, dl); destDir[dl] = 0;
    struct Writer w = {.block=chunkBytes};
    w.progress = progress; w.context = context; w.reserve = reserveBytes; w.compression = compression;
    w.outputDir = open(destDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (w.outputDir < 0) { close(root); return FAR_IO; }
    FARResult r = FAR_IO;
    int created = 0;
    unsigned leased = 0;
    if (fstatat(w.outputDir, base+1, &info, AT_SYMLINK_NOFOLLOW) == 0 || errno != ENOENT) goto cleanup_write;
    if (!outside_bundle(w.outputDir, root, &st)) { r = FAR_INVALID_PATH; goto cleanup_write; }
    /* Use "." under the pinned app descriptor, never reopen an absolute app
       pathname mid-transfer. Archives generated without the literal directory
       entry "Payload/" remain standards-compliant. */
    r = visit(&w, root, ".", rootName, 0, &st);
    if (r != FAR_OK) goto cleanup_write;
    w.scannedCount = w.entries;
    w.entries = 0;
    r = room(&w, compression == 0 ? w.total + w.meta : 0);
    if (r != FAR_OK) goto cleanup_write;
    if (progress && progress(context, 0, w.total)) { r = FAR_CANCELLED; goto cleanup_write; }
    struct FARPool gate = {.progress=progress,.context=context,.total=w.total};
    leased = acquire_workers(1,&gate);
    if (!leased) { r = FAR_CANCELLED; goto cleanup_write; }
    w.buffer = malloc(w.block);
    if (!w.buffer) { r = FAR_IO; goto cleanup_write; }
    int k = snprintf(part, sizeof(part), "%s/.feather-ipa-XXXXXX", destDir);
    if (k <= 0 || (size_t)k >= sizeof(part)) { r = FAR_INVALID_PATH; goto cleanup_write; }
    int tmp = mkstemp(part);
    if (tmp < 0) { r = sys_error(); goto cleanup_write; }
    created = 1;
    close(tmp);
    w.zip = zipOpen64(part, APPEND_STATUS_CREATE);
    if (!w.zip) { r = FAR_IO; goto cleanup_write; }
    r = visit(&w, root, ".", rootName, 0, &st);
    if (zipClose(w.zip, NULL) != ZIP_OK && r == FAR_OK) r = FAR_IO;
    if (r == FAR_OK && (w.total != w.done || w.scannedCount != w.entries)) r = FAR_INTEGRITY;
    if (r == FAR_OK && link(part,dest)) r = sys_error(); /* no-clobber publication */
cleanup_write:
    if (leased) release_workers(leased);
    if (created) unlink(part);
    free(w.buffer);
    close(w.outputDir);
    close(root);
    return r;
}

#include "Stream/FARStreamPlanImpl.h"
