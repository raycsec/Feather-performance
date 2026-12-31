// Host-test-only linker wrapper. No source bytes or stat identities are modified.
// Both symbol variants are covered, because the production source requests large
// file support on Linux and libc may redirect pread to pread64.
#define _GNU_SOURCE
#include <sys/types.h>
#include <unistd.h>
#include <stdatomic.h>
static _Atomic int active, flips;
void vtest_fault(int enabled){atomic_store(&active,enabled);atomic_store(&flips,0);}
int vtest_flips(void){return atomic_load(&flips);}
static ssize_t corrupt(ssize_t n,void *b){
    if(n>0&&atomic_load(&active)){
        ((unsigned char*)b)[0]^=1;atomic_fetch_add(&flips,1);
    }
    return n;
}
extern ssize_t __real_pread(int,void*,size_t,off_t);
extern ssize_t __real_pread64(int,void*,size_t,off64_t);
ssize_t __wrap_pread(int fd,void *b,size_t n,off_t off){return corrupt(__real_pread(fd,b,n,off),b);}
ssize_t __wrap_pread64(int fd,void *b,size_t n,off64_t off){return corrupt(__real_pread64(fd,b,n,off),b);}
