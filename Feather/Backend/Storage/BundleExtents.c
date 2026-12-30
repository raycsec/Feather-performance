// Copy-on-write extent sharing for a completed, still-private app bundle.
// Nothing here understands signatures or treats a filename as proof of equality.
#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include "BundleExtents.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <time.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/xattr.h>
#include <unistd.h>

#ifdef __APPLE__
#include <sys/attr.h>
#include <sys/clonefile.h>
#include <TargetConditionals.h>
#define MT(s) ((s).st_mtimespec)
#define AT(s) ((s).st_atimespec)
#else
#include <linux/fs.h>
#include <sys/ioctl.h>
#define MT(s) ((s).st_mtim)
#define AT(s) ((s).st_atim)
#endif

enum { chunk = 64 * 1024, minimum_size = 4096, max_depth = 64 };
static const int dir_flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
static const int read_flags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC;

typedef struct {
    FeatherExtentStats *stats;
    int scratch, error;
    atomic_bool *stop;
    const char *temporary_name;
    int (*cancelled)(void *);
    void *context;
    unsigned char a[chunk], b[chunk];
} Job;

static bool component(const char *s) {
    return s && *s && !strchr(s, '/') && strcmp(s, ".") && strcmp(s, "..");
}

static int open_beneath(int base, const char *rel) {
    char *path = strdup(rel), *cursor = path, *part;
    int d = dup(base);
    if (!path) { if (d >= 0) close(d); return -1; }
    while (d >= 0 && (part = strsep(&cursor, "/")) != NULL) {
        int next = component(part) ? openat(d, part, dir_flags) : -1;
        close(d);
        d = next;
    }
    free(path);
    return d;
}

static bool same_time(struct timespec a, struct timespec b) {
    return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec;
}

static bool same_object(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino;
}

static bool read_exact(int fd, void *buffer, size_t n, off_t off) {
    size_t done = 0;
    while (done < n) {
        ssize_t r = pread(fd, (char *)buffer + done, n-done, off+(off_t)done);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return false;
        done += (size_t)r;
    }
    return true;
}

static bool same_data(Job *j, int a, int b, off_t size) {
    for (off_t off = 0; off < size;) {
        if (atomic_load(j->stop) || (j->cancelled && j->cancelled(j->context))) { atomic_store(j->stop, true); return false; }
        size_t n = size - off < chunk ? (size_t)(size-off) : chunk;
        if (!read_exact(a, j->a, n, off) || !read_exact(b, j->b, n, off)) return false;
        j->stats->compared_bytes += n;
        if (memcmp(j->a, j->b, n)) return false;
        off += (off_t)n;
    }
    return true;
}

static bool ordinary_attrs(int fd) {
    // A large resource fork (or unrecognized xattr) is a conservative miss,
    // never a reason to silently copy metadata from another version.
#ifdef __APPLE__
    return flistxattr(fd, NULL, 0, 0) == 0;
#else
    return flistxattr(fd, NULL, 0) == 0;
#endif
}

#ifdef __APPLE__
// Compare security metadata (including variable-length ACL) returned by the
// filesystem. Compare the *clone*, whose inherited ACL may differ from source.
static bool same_darwin_metadata(Job *j, int original, int clone) {
    struct attrlist list = { .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_EXTENDED_SECURITY |
        ATTR_CMN_UUID | ATTR_CMN_GRPUUID | ATTR_CMN_FNDRINFO | ATTR_CMN_BKUPTIME };
    if (fgetattrlist(original, &list, j->a, chunk, FSOPT_REPORT_FULLSIZE) ||
        fgetattrlist(clone, &list, j->b, chunk, FSOPT_REPORT_FULLSIZE)) return false;
    uint32_t size;
    memcpy(&size, j->a, sizeof(size));
    if (size < sizeof(size) || size > chunk || memcmp(j->a, j->b, size)) return false;
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR && !TARGET_OS_MACCATALYST
    int protection = fcntl(original, F_GETPROTECTIONCLASS);
    if (protection < 0 || protection != fcntl(clone, F_GETPROTECTIONCLASS)) return false;
#endif
    return true;
}

static uint64_t clone_family(int fd) {
#ifdef ATTR_CMNEXT_CLONEID
    struct attrlist l = { .bitmapcount = ATTR_BIT_MAP_COUNT, .forkattr = ATTR_CMNEXT_CLONEID };
    struct __attribute__((packed)) { uint32_t size; uint64_t id; } r;
    if (!fgetattrlist(fd, &l, &r, sizeof(r), FSOPT_ATTR_CMN_EXTENDED) &&
        r.size == sizeof(r)) return r.id;
#endif
    return 0;
}
#endif

// A test executable may substitute the one filesystem primitive, not any of
// the path walking, verification, publication, or cleanup logic.
#ifdef FEATHER_EXTENT_TEST_CLONE
extern int feather_test_clone(int src, int scratch, const char *name);
#endif
static int clone_into(int src, int scratch, const char *name) {
#ifdef FEATHER_EXTENT_TEST_CLONE
    return feather_test_clone(src, scratch, name);
#elif defined(__APPLE__)
    return fclonefileat(src, scratch, name, 0);
#else
    int d = openat(scratch, name, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC, 0600);
    if (d < 0) return -1;
    int rc = ioctl(d, FICLONE, src), error = errno;
    close(d);
    if (rc) unlinkat(scratch, name, 0);
    errno = error;
    return rc;
#endif
}

static bool restore_metadata(Job *j, int original, int clone, struct stat s) {
    struct stat c;
    if (fstat(clone, &c) || !S_ISREG(c.st_mode) || c.st_nlink != 1 ||
        c.st_size != s.st_size || c.st_uid != s.st_uid || c.st_gid != s.st_gid ||
        same_object(&s, &c) || !ordinary_attrs(clone)) return false;
#ifdef __APPLE__
    if (s.st_flags || c.st_flags || !same_darwin_metadata(j, original, clone)) return false;
#else
    (void)j; (void)original;
#endif
    if ((s.st_mode & 07777) != (c.st_mode & 07777) && fchmod(clone, s.st_mode & 07777))
        return false;
    struct timespec times[] = {AT(s), MT(s)};
    if (futimens(clone, times)) return false;
#ifdef __APPLE__
    struct attrlist creation = { .bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_CRTIME };
    if (fsetattrlist(clone, &creation, &s.st_birthtimespec, sizeof(s.st_birthtimespec), 0))
        return false;
#endif
    if (fstat(clone, &c) || c.st_mode != s.st_mode || !same_time(MT(c), MT(s)))
        return false;
#ifdef __APPLE__
    if (!same_time(c.st_birthtimespec, s.st_birthtimespec)) return false;
#endif
    return true;
}

static bool match_file(Job *j, int dir, int source_dir, const char *name) {
    struct stat type;
    if (fstatat(source_dir, name, &type, AT_SYMLINK_NOFOLLOW) || !S_ISREG(type.st_mode)) return false;
    int orig = openat(dir, name, read_flags);
    if (orig < 0) return false;
    int src = openat(source_dir, name, read_flags), snap = -1;
    bool made = false, published = false;
    struct stat s, candidate, current;
    if (src < 0 || fstat(orig, &s) || fstat(src, &candidate) ||
        !S_ISREG(s.st_mode) || !S_ISREG(candidate.st_mode) || s.st_nlink != 1 ||
        s.st_size < minimum_size || candidate.st_size != s.st_size ||
        candidate.st_dev != s.st_dev || same_object(&s, &candidate) ||
        (s.st_mode & (S_ISUID | S_ISGID)) != 0) goto done;
#ifdef __APPLE__
    uint64_t family = clone_family(orig);
    // Skipping an already related pair (even a partially diverged one) is
    // only a performance hint; this path never substitutes bytes.
    if (family != 0 && family == clone_family(src)) {
        j->stats->same_clone_family++;
        goto done;
    }
    if (s.st_flags || candidate.st_flags) goto done;
#endif
    if (!ordinary_attrs(orig) || !ordinary_attrs(src)) goto done;
    // First clone the candidate. Verify this independent snapshot, not the
    // potentially concurrently edited/deleted published pathname.
    if (clone_into(src, j->scratch, j->temporary_name)) {
        if (errno == ENOSPC || errno == EDQUOT || errno == ENOTSUP ||
            errno == EOPNOTSUPP || errno == EXDEV) atomic_store(j->stop, true);
        goto done;
    }
    made = true;
    snap = openat(j->scratch, j->temporary_name, read_flags);
    if (snap < 0 || !same_data(j, orig, snap, s.st_size) ||
        !restore_metadata(j, orig, snap, s) ||
        fstatat(dir, name, &current, AT_SYMLINK_NOFOLLOW) ||
        !same_object(&s, &current) || current.st_nlink != 1 ||
        current.st_size != s.st_size || !same_time(MT(s), MT(current))) goto done;
    // The original is always present until this one atomic rename. No
    // hardlink is ever created. Scratch is outside Payload / the .app.
    if (renameat(j->scratch, j->temporary_name, dir, name)) goto done;
    made = false;
    j->stats->files_cloned++;
    j->stats->logical_bytes_cloned += (uint64_t)s.st_size;
    published = true;
done:
    if (snap >= 0) close(snap);
    if (made) unlinkat(j->scratch, j->temporary_name, 0);
    if (src >= 0) close(src);
    close(orig);
    return published;
}

// Conditional sharing has at most two file workers across the whole process.
// Only the internal, app-owned library is read. External inputs are never
// sought/read in parallel. Buffer large directories in batches, not a manifest.
enum { batch_limit = 24 };
typedef struct {
    char entries[batch_limit][NAME_MAX + 1];
    unsigned count;
} Batch;

typedef struct {
    void (*report)(void *, int64_t, int64_t);
    void *context;
    int64_t done, total;
    struct timespec last;
} Progress;

typedef struct {
    Job *job;
    const Batch *batch;
    Progress *progress;
    int dest, src;
    unsigned start, stride;
    bool changed;
} Lane;

// Hold only while reporting a completed file. The callback posts an update
// and returns; it must not synchronously re-enter this module.
static pthread_mutex_t counter_lock = PTHREAD_MUTEX_INITIALIZER;
static void file_finished(Progress *p) {
    if (!p->report) return;
    pthread_mutex_lock(&counter_lock);
    p->done++;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (p->done == p->total || now.tv_sec != p->last.tv_sec ||
        now.tv_nsec - p->last.tv_nsec >= 100000000L) {
        p->report(p->context, p->done, p->total);
        p->last = now;
    }
    pthread_mutex_unlock(&counter_lock);
}

static bool stopped(Job *j) {
    if (j->cancelled && j->cancelled(j->context)) atomic_store(j->stop, true);
    return atomic_load(j->stop);
}

static void *perform_lane(void *arg) {
    Lane *l = arg;
    for (unsigned i = l->start; i < l->batch->count && !stopped(l->job); i += l->stride) {
        if (l->src >= 0 && match_file(l->job, l->dest, l->src, l->batch->entries[i]))
            l->changed = true;
        file_finished(l->progress);
    }
    return NULL;
}

static bool flush_batch(Job *lead, Job *helper, Batch *batch, int dest, int src, Progress *p) {
    if (!batch->count) return false;
    Lane a = { .job = lead, .batch = batch, .progress = p, .dest = dest, .src = src, .stride = 1 };
    Lane b = { .job = helper, .batch = batch, .progress = p, .dest = dest, .src = src, .start = 1, .stride = 2 };
    pthread_t tid;
    bool parallel = src >= 0 && helper && batch->count > 1 && pthread_create(&tid, NULL, perform_lane, &b) == 0;
    if (parallel) a.stride = 2;
    perform_lane(&a);
    if (parallel) pthread_join(tid, NULL);
    batch->count = 0;
    return a.changed || b.changed;
}

static void visit(Job *j, Job *helper, int dest, int src, unsigned depth, Progress *p, bool counting) {
    struct stat parent;
    if (depth > max_depth || fstat(dest, &parent)) return;
    // A fresh description: the census must not advance the later work pass.
    int copy = openat(dest, ".", dir_flags);
    if (copy < 0) return;
    DIR *dir = fdopendir(copy);
    if (!dir) { close(copy); return; }
    // Keep only a bounded set of names *on the heap* per active level.
    Batch *batch = counting ? NULL : calloc(1, sizeof(Batch));
    if (!batch && !counting) { closedir(dir); return; }
    bool changed = false;
    struct dirent *entry;
    while (!stopped(j) && !j->error && (entry = readdir(dir))) {
        const char *n = entry->d_name;
        if (!component(n)) continue;
        struct stat s;
        if (fstatat(dest, n, &s, AT_SYMLINK_NOFOLLOW) || s.st_dev != parent.st_dev) continue;
        if (S_ISDIR(s.st_mode)) {
            int a = openat(dest, n, dir_flags);
            int b = src < 0 || counting ? -1 : openat(src, n, dir_flags);
            if (a >= 0) visit(j, helper, a, b, depth+1, p, counting);
            if (a >= 0) close(a);
            if (b >= 0) close(b);
        } else if (S_ISREG(s.st_mode) && s.st_size >= minimum_size) {
            if (counting) { p->total++; continue; }
            size_t len = strlen(n);
            if (len > NAME_MAX) continue;
            memcpy(batch->entries[batch->count++], n, len+1);
            if (batch->count == batch_limit && flush_batch(j, helper, batch, dest, src, p)) changed = true;
        }
    }
    closedir(dir);
    if (batch && !j->error && flush_batch(j, helper, batch, dest, src, p)) changed = true;
    free(batch);
    if (changed) {
        // Both lanes joined before this single restoration. Children never
        // rename in the parent directory and have already restored themselves.
        struct timespec times[] = {AT(parent), MT(parent)};
        if (futimens(dest, times)) j->error = errno;
    }
}

static pthread_mutex_t disk_budget = PTHREAD_MUTEX_INITIALIZER;

int feather_compact_bundle(const char *temporary_root, const char *work_name,
                          const char *app_relative, const char *documents_root,
                          const char *candidate_relative, const char *scratch_name,
                          int (*cancelled)(void *), void (*progress)(void *, int64_t, int64_t),
                          void *context, FeatherExtentStats *stats) {
    *stats = (FeatherExtentStats){0};
    if (!component(work_name) || !component(scratch_name)) return 0;
    int tmp = open(temporary_root, dir_flags), docs = open(documents_root, dir_flags);
    int work = tmp < 0 ? -1 : openat(tmp, work_name, dir_flags);
    int dst = work < 0 ? -1 : open_beneath(work, app_relative);
    int src = docs < 0 ? -1 : open_beneath(docs, candidate_relative);
    int error = 0;
    if (dst >= 0 && src >= 0 && !mkdirat(work, scratch_name, 0700)) {
        int scratch = openat(work, scratch_name, dir_flags);
        Job *j = calloc(1, sizeof(Job));
        if (scratch >= 0 && j) {
            j->scratch = scratch; j->stats = stats; j->cancelled = cancelled; j->context = context;
            atomic_bool stop = false;
            Progress p = { .report = progress, .context = context };
            j->stop = &stop; j->temporary_name = "candidate";
            // If cancellation arrives while another large job owns the disk
            // budget, do not make the user wait for that job to finish.
            int lock_result;
            while ((lock_result = pthread_mutex_trylock(&disk_budget)) == EBUSY && !stopped(j)) {
                struct timespec backoff = {0, 50000000L};
                nanosleep(&backoff, NULL);
            }
            if (!lock_result) {
                Job *helper = calloc(1, sizeof(Job));
                FeatherExtentStats other = {0};
                if (helper) {
                    helper->stats = &other; helper->scratch = scratch; helper->stop = &stop;
                    helper->temporary_name = "candidate-2";
                    helper->cancelled = cancelled; helper->context = context;
                }
                if (progress) {
                    progress(context, 0, 0); // census: denominator still unknown
                    visit(j, NULL, dst, -1, 0, &p, true);
                    if (!stopped(j)) progress(context, 0, p.total);
                }
                visit(j, helper, dst, src, 0, &p, false);
                stats->files_cloned += other.files_cloned;
                stats->logical_bytes_cloned += other.logical_bytes_cloned;
                stats->same_clone_family += other.same_clone_family;
                stats->compared_bytes += other.compared_bytes;
                free(helper);
                pthread_mutex_unlock(&disk_budget);
            }
            error = j->error;
        }
        free(j);
        if (scratch >= 0) close(scratch);
        unlinkat(work, scratch_name, AT_REMOVEDIR);
    }
    if (src >= 0) close(src);
    if (dst >= 0) close(dst);
    if (work >= 0) close(work);
    if (docs >= 0) close(docs);
    if (tmp >= 0) close(tmp);
    return error;
}
