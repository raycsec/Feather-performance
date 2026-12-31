#include "ExternalAppProgram.h"
#include "../SignaturePresence/FPSignaturePresence.h"
#include <errno.h>
#include <unistd.h>

static uint32_t le(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1]<<8 | (uint32_t)p[2]<<16 | (uint32_t)p[3]<<24;
}
static int window(void *context, uint64_t off, void *buffer, size_t n) {
    uint8_t *out = buffer;
    while (n) {
        ssize_t k = pread(*(int *)context, out, n, (off_t)off);
        if(k < 0 && errno == EINTR) continue;
        if(k <= 0) return k < 0 ? errno : EIO;
        n -= (size_t)k; out += k; off += (size_t)k;
    }
    return 0;
}
FEExternalProgramStatus fe_external_program_status(int fd, uint64_t size, uint32_t kind) {
    uint8_t h[32], cmd[24];
    if(size < sizeof(h)) return FE_EXTERNAL_PROGRAM_UNSUPPORTED;
    if(window(&fd,0,h,sizeof(h))) return FE_EXTERNAL_PROGRAM_READ_ERROR;
    // Thin little-endian arm64; do not thin, decrypt or repair other inputs.
    if(le(h)!=0xfeedfacf || le(h+4)!=0x0100000c || le(h+12)!=kind) return FE_EXTERNAL_PROGRAM_UNSUPPORTED;
    uint32_t n=le(h+16), span=le(h+20), at=0;
    if(!n || n>8192 || span>4U<<20 || span>size-sizeof(h) || n>span/8) return FE_EXTERNAL_PROGRAM_UNSUPPORTED;
    for(uint32_t i=0;i<n;i++){
        if(span-at<8) return FE_EXTERNAL_PROGRAM_UNSUPPORTED;
        if(window(&fd,32+at,cmd,8)) return FE_EXTERNAL_PROGRAM_READ_ERROR;
        uint32_t c=le(cmd), len=le(cmd+4);
        if(len<8 || len%8 || len>span-at) return FE_EXTERNAL_PROGRAM_UNSUPPORTED;
        // LC_ENCRYPTION_INFO[_64]: refusal only, even on ambiguous lengths.
        if(c==0x21 || c==0x2c) {
            if(len<24) return FE_EXTERNAL_PROGRAM_UNSUPPORTED;
            if(window(&fd,32+at,cmd,24)) return FE_EXTERNAL_PROGRAM_READ_ERROR;
            if(le(cmd+16)!=0) return FE_EXTERNAL_PROGRAM_PROTECTED;
        }
        at+=len;
    }
    return at==span ? FE_EXTERNAL_PROGRAM_SUPPORTED : FE_EXTERNAL_PROGRAM_UNSUPPORTED;
}
int fe_external_program(int fd, uint64_t size, uint32_t kind) {
    return fe_external_program_status(fd,size,kind)==FE_EXTERNAL_PROGRAM_SUPPORTED;
}
int fe_external_signature_hint(int fd,uint64_t size) {
    return fp_probe_signature(size,window,&fd)==FP_SIG_CANDIDATE;
}
