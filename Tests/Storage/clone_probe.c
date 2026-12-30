// Test seam: distinct, independently writable inodes on filesystems without
// native reflink. This NEVER ships in Feather and is NOT a storage benchmark.
#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/attr.h>
#endif

int feather_test_clone(int from, int dir, const char *name) {
    const char *fault = getenv("FEATHER_TEST_CLONE");
    if (fault && !strcmp(fault, "full")) { errno = ENOSPC; return -1; }
    int fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd < 0) return -1;
    char bytes[8192];
    ssize_t n; off_t pos = 0;
    while ((n = pread(from, bytes, sizeof(bytes), pos)) > 0) {
        if (fault && !strcmp(fault, "corrupt")) bytes[n-1] ^= 1;
        if (write(fd, bytes, (size_t)n) != n) { n = -1; break; }
        pos += n;
    }
    close(fd);
    if (fault && !strcmp(fault, "crash")) _exit(42);
    if (n < 0) { unlinkat(dir, name, 0); return -1; }
    return 0;
}

// Returns filesystem-reported physically private bytes, not st_size/st_blocks.
long long extent_private_bytes(const char *path) {
#if defined(__APPLE__) && defined(ATTR_CMNEXT_PRIVATESIZE)
    struct attrlist l = { .bitmapcount = ATTR_BIT_MAP_COUNT, .forkattr = ATTR_CMNEXT_PRIVATESIZE };
    struct __attribute__((packed)) { uint32_t len; off_t bytes; } r;
    if (!getattrlist(path, &l, &r, sizeof(r), FSOPT_ATTR_CMN_EXTENDED) && r.len == sizeof(r))
        return r.bytes;
#else
    (void)path;
#endif
    return -1;
}
