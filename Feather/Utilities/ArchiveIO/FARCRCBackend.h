#ifndef FEATHER_EXPORT_CRC_BACKEND_H
#define FEATHER_EXPORT_CRC_BACKEND_H
/* IEEE CRC-32 for the raw ZIP member, never an authentication primitive. Use
 * the SDK's libz by default. On compiler-supported little-endian arm64, try
 * ARMv8 CRC instructions, only using that backend if it matches the standard
 * vector and consistently beats the platform's (often accelerated) libz.
 * No chip-name strings, private APIs, GPU entitlement or forced ISA flag. */
#include <stdint.h>
#include <string.h>
#include <zlib.h>
#if defined(__aarch64__) && defined(__ARM_FEATURE_CRC32) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
#include <arm_acle.h>
#include <pthread.h>
#include <time.h>
static uint32_t far_crc_arm(const unsigned char *p,size_t n) {
    uint32_t c=UINT32_MAX;
    while(n>=8){uint64_t word;memcpy(&word,p,8);c=__crc32d(c,word);p+=8;n-=8;}
    while(n--){c=__crc32b(c,*p++);}
    return ~c;
}
static pthread_once_t far_crc_once=PTHREAD_ONCE_INIT;
static int far_crc_arm_is_faster;
static uint64_t far_crc_time(void) {
    struct timespec t;if(clock_gettime(CLOCK_MONOTONIC,&t))return 0;
    return (uint64_t)t.tv_sec*1000000000u+(uint64_t)t.tv_nsec;
}
static void far_crc_calibrate(void) {
    static const unsigned char vector[]="123456789";
    if(far_crc_arm(vector,9)!=UINT32_C(0xcbf43926))return;
    unsigned char sample[16384+1];
    uint32_t x=1;
    for(size_t i=0;i<sizeof(sample);i++){x=x*1664525u+1013904223u;sample[i]=(unsigned char)(x>>24);}
    unsigned wins=0;
    for(unsigned trial=0;trial<4;trial++) {
        uint64_t dt[2]={0};uint32_t sum[2]={0};
        for(unsigned order=0;order<2;order++) {
            unsigned arm=order^(trial&1);uint64_t before=far_crc_time();
            for(unsigned j=0;j<8;j++){
                const unsigned char *p=sample+(j&1);unsigned n=16384u-j;
                sum[arm]^=arm?far_crc_arm(p,n):(uint32_t)crc32(0,p,n);
            }
            uint64_t after=far_crc_time();if(!before||after<=before)return;
            dt[arm]=after-before;
        }
        if(sum[0]!=sum[1])return;
        if(dt[1]<dt[0]-dt[0]/10)wins++;
    }
    far_crc_arm_is_faster=wins==4;
}
#endif
/* Caller limits n to the fixed fragment size, never a whole IPA. */
static inline uint32_t far_crc32_block(const unsigned char *p,unsigned n){
#if defined(__aarch64__) && defined(__ARM_FEATURE_CRC32) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
    pthread_once(&far_crc_once,far_crc_calibrate);
    if(far_crc_arm_is_faster)return far_crc_arm(p,n);
#endif
    return (uint32_t)crc32(0,p,n);
}
#endif
