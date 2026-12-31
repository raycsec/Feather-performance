#include "FARCompressionPolicy.h"
/* Streaming extraction into a disposable private workspace. The Zip 2.1.2
   SPM product already links this exact MiniZip implementation. */
#ifndef __APPLE__
#define _FILE_OFFSET_BITS 64
#define _GNU_SOURCE
#endif
#include "FeatherArchiveIO.h"
#include "../PortablePath/FPPathKey.h"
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

// ZIP bit 11 distinguishes UTF-8 from legacy encodings. Do not guess or
// transcode byte-ambiguous names. Only comparison keys are normalized.
static int checked_name(const char *s,size_t len,int trailingSlash,int allowUTF8) {
    if(!len || len>=FAR_PATH || s[0]=='/')return 0;
    size_t start=0;unsigned depth=0;int unicode=0;
    for(size_t i=0;i<=len;i++){
        if(i!=len && s[i]!='/') {
            unsigned c=(unsigned char)s[i];
            if(c>=128){if(!allowUTF8)return 0;unicode=1;}
            else if(!fp_ascii_ok(c))return 0;
            continue;
        }
        size_t n=i-start;if(!n)return i==len && trailingSlash && i!=0;
        if(++depth>FAR_DEPTH || n>NAME_MAX || !fp_shape(s+start,n))return 0;
        if(unicode){char key[FP_KEY_MAX];if(!fp_key(s+start,n,key))return 0;}
        start=i+1;unicode=0;
    }
    return 1;
}
static int safe_name(const char *s,size_t len,int trailingSlash) {
    return checked_name(s,len,trailingSlash,1);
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
    if (!checked_name(name,*len,1,(m->flag&(1u<<11))!=0)) return FAR_INVALID_PATH;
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
#include "FARWorkerGate.h"
/* Called only by the owner of an export lease. First reduce new admission
   capacity on pressure, but keep OCCUPIED unchanged until actual retirement. */
static unsigned export_target(struct FARLease *lease) {
    unsigned live=lease->live?clamp_workers(lease->live()):FAR_MAX_WORKERS;
    pthread_mutex_lock(&workersLock);
    if (live<lease->ceiling) lease->ceiling=live;
    unsigned cap=lease->ceiling;
    for (struct FARLease *a=activeLeases;a;a=a->next) if (a->ceiling<cap) cap=a->ceiling;
    unsigned others=occupied-lease->slots;
    unsigned target=firstWait || cap<=others ? 1u : cap-others;
    if (target>lease->slots) target=lease->slots;
    pthread_mutex_unlock(&workersLock);
    return target;
}
static void export_retire(struct FARLease *lease,unsigned keep) {
    // This lease is exclusively owned, never freed here. A waiting peer may
    // wake immediately, so call ONLY after joins and buffer deallocation.
    if (keep && keep<lease->slots) release_workers(lease,lease->slots-keep);
}
int FARAcquireCodecBudget(unsigned wanted,unsigned capacity,FARWorkerCeiling live,FARProgress stop,
                          void *ctx,FARCodecLease **out,unsigned *granted) {
    if (!out || *out || !granted) return EINVAL;
    *granted=0;
    FARCodecLease *lease=calloc(1,sizeof(*lease));
    if (!lease) return ENOMEM;
    *granted=acquire_workers(lease,clamp_workers(wanted),clamp_workers(capacity),live,stop,ctx,0);
    if (!*granted) { free(lease);return ECANCELED; }
    lease->live=live;lease->target=export_target;lease->retire=export_retire;
    *out=lease;return 0;
}
void FARReleaseCodecBudget(FARCodecLease *lease) {
    if (lease) { release_workers(lease,lease->slots);free(lease); }
}
#define FAR_RANGE_MAX 2048u
struct FARPool {
    int root;
    uint64_t total, done, reserve, checkAt, ticks, bytes[FAR_MAX_WORKERS];
    unsigned block, stride, nextRange, ranges;
    uint64_t count;
    unz64_file_pos *positions;
    struct FARLease lease;
    FARWorkerCeiling ceiling;
    time_t lastSample;
    FARResult error;
    pthread_mutex_t lock;
    FARProgress progress;
    void *context;
};
struct FARLane { struct FARPool *pool; unzFile zip; unsigned id; int fd; unsigned char *buffer; };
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
/* C progress callbacks from multiple readers are serialized. Never race
   Swift observers and never report a regression or an invented percentage. */
static FARResult advance(struct FARLane *l, uint64_t n) {
    struct FARPool *p = l->pool;
    pthread_mutex_lock(&p->lock);
    // Recheck OS conditions on a coarse clock, not through Swift for every
    // small member or chunk. The lease may shrink, never grow, during work.
    if (p->ceiling && (p->ticks % 16u)==0) {
        struct timespec now;
        if (clock_gettime(CLOCK_MONOTONIC,&now)==0 && now.tv_sec!=p->lastSample) {
            p->lastSample=now.tv_sec;
            reduce_ceiling(&p->lease,p->ceiling());
        }
    }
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
/* Checkpoints contain offsets only (at most 32 KiB). Dynamic claims walk
   disjoint contiguous member ranges; N lanes do not rescan the directory N
   times. A missing checkpoint allocation is a pre-write serial fallback. */
static FARResult inflate_range(struct FARLane *l,unsigned range) {
    struct FARPool *p=l->pool;
    unz_file_info64 m;
    char name[FAR_PATH];
    uint64_t count=p->count;
    int rc;
    if (p->positions) {
        count-=(uint64_t)range*p->stride;
        if (count>p->stride) count=p->stride;
        if (unzGoToFilePos64(l->zip,&p->positions[range])!=UNZ_OK) return FAR_INVALID_ARCHIVE;
        rc=unzGetCurrentFileInfo64(l->zip,&m,name,sizeof(name),NULL,0,NULL,0);
    } else rc=unzGoToFirstFile2(l->zip,&m,name,sizeof(name),NULL,0,NULL,0);
    for (uint64_t i=0;i<count;++i) {
        if (rc!=UNZ_OK) return FAR_INVALID_ARCHIVE;
        FARResult r=advance(l,0);
        int kind,shape; size_t len;
        if (r==FAR_OK) r=(FARResult)classify(&m,name,&kind,&len);
        if (r==FAR_OK) r=map_layout(name,&len,kind,&shape);
        if (r==FAR_OK && len>8 && !strncmp(name,"Payload/",8)) r=extract_one(l,m,name,len,kind,l->buffer);
        if (r!=FAR_OK) return r;
        if (i+1<count) rc=unzGoToNextFile2(l->zip,&m,name,sizeof(name),NULL,0,NULL,0);
    }
    return FAR_OK;
}
static void *inflate_members(void *arg) {
    struct FARLane *l=arg;
    struct FARPool *p=l->pool;
    FARResult r=FAR_OK;
    while (!yield_extra(&p->lease,l->id)) {
        pthread_mutex_lock(&p->lock);
        unsigned range=p->nextRange;
        if (p->error==FAR_OK && range<p->ranges) ++p->nextRange; else range=p->ranges;
        pthread_mutex_unlock(&p->lock);
        if (range==p->ranges) break;
        r=inflate_range(l,range);
        if (r!=FAR_OK) {
            pthread_mutex_lock(&p->lock);
            if (p->error==FAR_OK) p->error=r;
            pthread_mutex_unlock(&p->lock);
            break;
        }
    }
    free(l->buffer);
    if (l->id) { unzClose(l->zip); close(l->fd); }
    release_workers(&p->lease,1);
    return NULL;
}
FARResult FARExtractIPAWithOptions(const char *source, const char *workspace, uint64_t maxBytes,
                                   uint64_t reserveBytes, unsigned maxWorkers, FARExtractionStats *stats,
                                   FARProgress progress, void *context) {
    return FARExtractIPAWithBudget(source,workspace,maxBytes,reserveBytes,maxWorkers,FAR_BLOCK,stats,progress,context);
}
static FARResult unicode_spelling_proof(int fd,FARProgress cb,void *user);
static FARResult extract_source(int fd,const char *source, const char *workspace, uint64_t maxBytes,
                                  uint64_t reserveBytes, unsigned maxWorkers, unsigned chunkBytes,
                                  FARWorkerCeiling ceiling, FARExtractionStats *stats, FARProgress progress, void *context) {
    if (chunkBytes != (64u << 10) && chunkBytes != FAR_BLOCK) return FAR_LIMIT;
    if (stats) memset(stats,0,sizeof(*stats));
    if (fd < 0 || !workspace) return FAR_IO;
    struct stat st;
    if (fstat(fd,&st) || !S_ISREG(st.st_mode)) return FAR_IO;
    int root=open(workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if (root<0) return sys_error();
    if (!empty_dir(root)) { close(root); return FAR_IO; }
    unzFile zip=open_source(NULL,fd);
    if (!zip) { close(root); return FAR_INVALID_ARCHIVE; }
    struct FARPool pool={.block=chunkBytes,.root=root,.progress=progress,.context=context,.reserve=reserveBytes};
    if (pthread_mutex_init(&pool.lock,NULL)) { close(root);unzClose(zip);return FAR_IO; }
    FARResult result=FAR_INVALID_ARCHIVE;
    unz_global_info64 global;
    if (unzGetGlobalInfo64(zip,&global) != UNZ_OK || !global.number_entry || global.number_disk_with_CD) goto cleanup;
    if (global.number_entry > FAR_ENTRIES) {result=FAR_LIMIT;goto cleanup;}
    uint64_t total=0, entries=0, diskEstimate=0, largest=0, members=0, substantial=0;
    unsigned cap=maxWorkers?clamp_workers(maxWorkers):2;
    pool.count=global.number_entry; pool.ceiling=ceiling;
    if (cap>1) {
        pool.stride=(unsigned)((pool.count+FAR_RANGE_MAX-1)/FAR_RANGE_MAX);
        pool.ranges=(unsigned)((pool.count+pool.stride-1)/pool.stride);
        pool.positions=calloc(pool.ranges,sizeof(*pool.positions));
    }
    char name[FAR_PATH]; struct FARLayout layout={0};int has_unicode=0;
    unz_file_info64 m;
    int rc=unzGoToFirstFile2(zip,&m,name,sizeof(name),NULL,0,NULL,0);
    for (; rc == UNZ_OK; rc=unzGoToNextFile2(zip,&m,name,sizeof(name),NULL,0,NULL,0)) {
        if (entries<global.number_entry && pool.positions && entries%pool.stride==0 &&
            unzGetFilePos64(zip,&pool.positions[entries/pool.stride])!=UNZ_OK) { result=FAR_INVALID_ARCHIVE;goto cleanup; }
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
        if(!has_unicode)for(size_t k=8;k<len;k++)if((unsigned char)name[k]>=128){has_unicode=1;break;}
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
        if (largest<m.uncompressed_size) largest=m.uncompressed_size;
        if (kind!=S_IFDIR) ++members;
        if (m.uncompressed_size>=(256u<<10)) ++substantial;
    }
    if (rc!=UNZ_END_OF_LIST_OF_FILE || entries!=global.number_entry) {result=FAR_INVALID_ARCHIVE;goto cleanup;}
    result=finish_layout(&layout);if(result!=FAR_OK)goto cleanup;
    // Complex metadata, symlinks or a low direct-import budget can select
    // staged extraction. Prove Unicode directory spellings even on that path,
    // before workers can merge sibling aliases on a normalizing filesystem.
    if(has_unicode){result=unicode_spelling_proof(fd,progress,context);if(result!=FAR_OK)goto cleanup;}
    uint64_t freeBytes;
    if (!remaining_space(root,&freeBytes)) {result=FAR_IO;goto cleanup;}
    if (freeBytes<reserveBytes || diskEstimate>freeBytes-reserveBytes) {result=FAR_PREFLIGHT_SPACE;goto cleanup;}
    pool.total=total;
    if (progress && progress(context,0,total)) {result=FAR_CANCELLED;goto cleanup;}
    // Stay serial for one dominant stream, short jobs, or tight spare space
    // AFTER accounting for all logical output, metadata and the reserve.
    uint64_t extra=freeBytes-reserveBytes-diskEstimate;
    unsigned desired=1;
    if (pool.positions && extra>=(64u<<20) && total>=(16u<<20)) {
        uint64_t independent=total-largest;
        uint64_t useful=1+independent/(4u<<20);
        desired=useful<cap?(unsigned)useful:cap;
        // Metadata-heavy workloads paid extra CPU at six lanes in the
        // calibration. Reserve that tier for substantial independent work.
        if (desired>4 && (substantial<6 || substantial*4<members)) desired=4;
        if (desired>members) desired=(unsigned)members;
        if (!desired) desired=1;
    }
    if (extra<(64u<<20)) cap=1;
    unsigned granted=acquire_workers(&pool.lease,desired,cap,ceiling,progress,context,total);
    if (!granted) {result=FAR_CANCELLED;goto cleanup;}
    // A FIFO wait is not a space reservation. Revalidate before touching the
    // workspace (other providers/jobs can still consume blocks during writes).
    if (!remaining_space(root,&freeBytes)) result=FAR_IO;
    else if (freeBytes<reserveBytes || diskEstimate>freeBytes-reserveBytes) result=FAR_PREFLIGHT_SPACE;
    if (result!=FAR_OK) {release_workers(&pool.lease,granted);goto cleanup;}
    if (granted>1 && freeBytes-reserveBytes-diskEstimate<(64u<<20)) {
        reduce_ceiling(&pool.lease,1);release_workers(&pool.lease,granted-1);granted=1;
    }
    if (granted==1) { free(pool.positions); pool.positions=NULL; pool.ranges=1; }
    struct FARLane lanes[FAR_MAX_WORKERS]={{&pool,zip,0,-1,NULL}};
    pthread_t threads[FAR_MAX_WORKERS-1];
    unsigned started=1;
    lanes[0].buffer=malloc(chunkBytes);
    if (!lanes[0].buffer) {release_workers(&pool.lease,granted);result=FAR_IO;goto cleanup;}
    for (;started<granted;++started) {
        struct FARLane *l=&lanes[started];
        l->pool=&pool;l->id=started;l->fd=fcntl(fd,F_DUPFD_CLOEXEC,0);
        if (l->fd<0) break;
        // Each fd uses buffered pread, not a seek offset shared by dup.
        l->zip=open_source(NULL,l->fd);
        l->buffer=malloc(chunkBytes);
        if (l->zip && l->buffer && pthread_create(&threads[started-1],NULL,inflate_members,l)==0) continue;
        if (l->zip) unzClose(l->zip);
        close(l->fd); free(l->buffer); break;
    }
    if (started<granted) release_workers(&pool.lease,granted-started);
    inflate_members(&lanes[0]);
    for (unsigned i=1;i<started;++i) pthread_join(threads[i-1],NULL);
    result=pool.error;
    struct stat end;
    if (result==FAR_OK && (pool.done!=total || fstat(fd,&end) || !unchanged(st,end) ||
        (source && (stat(source,&end) || !unchanged(st,end))))) result=FAR_INTEGRITY;
    if (stats) {stats->workerCount=started;memcpy(stats->workerBytes,pool.bytes,sizeof(pool.bytes));}
cleanup:
    free(pool.positions);pthread_mutex_destroy(&pool.lock);unzClose(zip);close(root);return result;
}
FARResult FARExtractAdaptive(const char *source, const char *workspace, uint64_t maxBytes, uint64_t reserve,
                             unsigned workers, unsigned chunkBytes, FARWorkerCeiling ceiling,
                             FARExtractionStats *stats,FARProgress cb,void *ctx) {
    if (stats) memset(stats,0,sizeof(*stats));
    if (!source) return FAR_IO;
    int fd=open(source,O_RDONLY|O_CLOEXEC|O_NONBLOCK);
    if (fd<0) return FAR_IO;
    FARResult r=extract_source(fd,source,workspace,maxBytes,reserve,workers,chunkBytes,ceiling,stats,cb,ctx);
    close(fd);return r;
}
FARResult FARExtractIPAWithBudget(const char *source, const char *workspace, uint64_t maxBytes,
                                  uint64_t reserveBytes, unsigned maxWorkers, unsigned chunkBytes,
                                  FARExtractionStats *stats, FARProgress progress, void *context) {
    return FARExtractAdaptive(source,workspace,maxBytes,reserveBytes,maxWorkers,chunkBytes,NULL,stats,progress,context);
}
FARResult FARExtractPinnedAdaptive(int fd,const char *workspace,uint64_t reserve,unsigned workers,
                                  unsigned chunkBytes,FARWorkerCeiling ceiling,FARExtractionStats *stats,
                                  FARProgress cb,void *context) {
    return extract_source(fd,NULL,workspace,0,reserve,workers,chunkBytes,ceiling,stats,cb,context);
}
FARResult FARExtractPinnedIPA(int fd,const char *workspace,uint64_t reserve,unsigned workers,
                              unsigned chunkBytes,FARProgress cb,void *context) {
    return FARExtractPinnedAdaptive(fd,workspace,reserve,workers,chunkBytes,NULL,NULL,cb,context);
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
        !safe_name(appName, strlen(appName), 0) || !is_app_component(appName,strlen(appName)))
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
    struct FARLease lease={0};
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
    leased = acquire_workers(&lease,1,chunkBytes==FAR_BLOCK?2u:1u,NULL,progress,context,w.total);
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
    if (leased) release_workers(&lease,leased);
    if (created) unlink(part);
    free(w.buffer);
    close(w.outputDir);
    close(root);
    return r;
}

#include "Stream/FARStreamPlanImpl.h"
