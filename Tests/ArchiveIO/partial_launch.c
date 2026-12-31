#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
static unsigned attempts;
static int test_create(pthread_t *t,const pthread_attr_t *a,void *(*fn)(void *),void *context) {
    const char *fail=getenv("FEATHER_FAIL_CREATE");
    if (fail && attempts++==(unsigned)strtoul(fail,NULL,10)) return EAGAIN;
    return pthread_create(t,a,fn,context);
}
/* Change only the reported free blocks; never fill a host or user volume. */
#ifdef __APPLE__
#include <sys/mount.h>
#define TEST_STATFS statfs
#define SYSTEM_SPACE fstatfs
#else
#include <sys/statvfs.h>
#define TEST_STATFS statvfs
#define SYSTEM_SPACE fstatvfs
#endif
static int test_space(int fd,struct TEST_STATFS *out) {
    static unsigned calls;
    int rc=SYSTEM_SPACE(fd,out);
    const char *after=getenv("FEATHER_FAIL_SPACE_AFTER");
    if (!rc && after && calls++>=(unsigned)strtoul(after,NULL,10)) out->f_bavail=0;
    return rc;
}
#ifdef __APPLE__
#define fstatfs test_space
#else
#define fstatvfs test_space
#endif
#define pthread_create test_create
#include "../../Feather/Utilities/ArchiveIO/FeatherArchiveIO.c"
