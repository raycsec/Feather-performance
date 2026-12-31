/* Observe join and free on the real pool implementation. No virtual clock,
   mock gate, alternate sink, private fixture or production test hook. */
#ifndef __APPLE__
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#endif
#include <pthread.h>
#include <stdlib.h>
#include <stdatomic.h>
static atomic_uint threads,buffers;
unsigned test_live_threads(void) {return atomic_load(&threads);}
unsigned test_slot_buffers(void) {return atomic_load(&buffers);}
static int observe_create(pthread_t *t,const pthread_attr_t *a,void *(*f)(void *),void *arg) {
    int e=pthread_create(t,a,f,arg);if (!e) atomic_fetch_add(&threads,1);return e;
}
static int observe_join(pthread_t t,void **v) {
    int e=pthread_join(t,v);if (!e) atomic_fetch_sub(&threads,1);return e;
}
static void *observe_malloc(size_t n) {
    void *p=malloc(n);if(p) atomic_fetch_add(&buffers,1);return p;
}
static void *observe_calloc(size_t n,size_t k) {
    void *p=calloc(n,k);if(p) atomic_fetch_add(&buffers,1);return p;
}
static void observe_free(void *p) {if(p) atomic_fetch_sub(&buffers,1);free(p);}
#define pthread_create observe_create
#define pthread_join observe_join
#define malloc observe_malloc
#define calloc observe_calloc
#define free observe_free
#include "../../Feather/Utilities/ArchiveIO/FARDeflatePool.h"
#undef pthread_create
#undef pthread_join
#undef malloc
#undef calloc
#undef free
#include "../../Feather/Utilities/ArchiveIO/FARStreamWriter.c"
