#ifndef FEATHER_ADAPTIVE_COMPRESSION_H
#define FEATHER_ADAPTIVE_COMPRESSION_H
#include <stddef.h>
#include <string.h>
/* Only content signatures, never filenames. Unknown or short samples use fast
 * Deflate. The compression method changes a ZIP envelope, not any member byte. */
static inline int far_adaptive_level(const unsigned char *p, size_t n) {
    if(!p) return 1;
    if(n>=8 && memcmp(p,"\211PNG\015\012\032\012",8)==0) return 0;
    if(n>=3 && p[0]==0xff && p[1]==0xd8 && p[2]==0xff) return 0;
    if(n>=4 && memcmp(p,"PK\003\004",4)==0) return 0;
    if(n>=3 && p[0]==0x1f && p[1]==0x8b && p[2]==8) return 0;
    /* ISO media container is only an entropy hint: match known compressed brands,
       not every ISO box (uncompressed variants do exist). */
    if(n>=12 && memcmp(p+4,"ftyp",4)==0 &&
       (!memcmp(p+8,"heic",4)||!memcmp(p+8,"heix",4)||!memcmp(p+8,"avif",4)||
        !memcmp(p+8,"mp42",4)||!memcmp(p+8,"isom",4)))return 0;
    return 1;
}
#endif
