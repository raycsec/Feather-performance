// Thin native wrapper for the production header. Uses the platform digest.
#include <stddef.h>
#include <stdlib.h>
static int fault;static size_t requested;
static void *scratch(size_t n){if(n>requested)requested=n;return fault?NULL:malloc(n);}
#define malloc scratch
#include "FSSnapshotCodec.h"
#undef malloc
void memory_fault(int f){fault=f;requested=0;}
size_t max_request(void){return requested;}
int obvious(const uint8_t *p,size_t n){return fsc_obvious_repeat(p,n);}
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
static void sum(const void *p,size_t n,uint8_t out[32]){(void)CC_SHA256(p,(CC_LONG)n,out);}
#else
#include <openssl/sha.h>
static void sum(const void *p,size_t n,uint8_t out[32]){(void)SHA256(p,n,out);}
#endif
int pack(const uint8_t *p,size_t n,int enabled,uint8_t *out,size_t *out_n) {
    uint8_t key[32],*owned=NULL;sum(p,n,key);
    int yes=fsc_pack(p,n,key,enabled,&owned,out_n);
    memcpy(out,yes?owned:p,*out_n);free(owned);return yes;
}
int unpack(uint8_t *block,size_t n,const uint8_t key[32],size_t *out_n) {
    return fsc_unpack(block,n,key,out_n,sum);
}
