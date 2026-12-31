/* One additional non-device process: which publicly available backend wins
 * this process's own calibration? Never force arm64 instructions. */
#include "../../../Feather/Utilities/ArchiveIO/FARCRCBackend.h"
#include <stdio.h>
int main(void) {
    unsigned char block[16384+3]; uint32_t x=1;
    for(size_t i=0;i<sizeof(block);i++){x=x*1664525u+1013904223u;block[i]=(unsigned char)(x>>24);}
    for(unsigned off=0;off<3;off++)for(unsigned n=0;n<=16384;n=n?2*n:1){
        if(far_crc32_block(block+off,n)!=(uint32_t)crc32(0,block+off,n))return 1;
    }
#if defined(__aarch64__) && defined(__ARM_FEATURE_CRC32) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
    printf("{\"compiled_arm_crc_candidate\":true,\"selected_in_probe\":\"%s\"}\n",far_crc_arm_is_faster?"armv8-ieee":"sdk-libz");
#else
    puts("{\"compiled_arm_crc_candidate\":false,\"selected_in_probe\":\"sdk-libz\"}");
#endif
    return 0;
}
