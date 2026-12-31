// Isolated, known-password synthetic input only. This process DISALLOWS algorithms;
// it never enables legacy providers or touches device credentials.
#include "PublicSigningMetadata.h"
#include <openssl/evp.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
int main(int argc,char **argv) {
    if (argc!=2) return 2;
    FILE *f=fopen(argv[1],"rb"); if (!f) return 2;
    uint8_t buf[32768]; size_t n=fread(buf,1,sizeof(buf),f); int exact=feof(f)&&!ferror(f);
    fclose(f); if (!n||!exact) return 2;
    PMCertificate c={0};
    if (pm_inspect_identity(buf,n,"fixture-known-value",&c)!=PM_ID_OK) return 3;
    pm_clear_certificate(&c);
    if (EVP_set_default_properties(NULL,"provider=p8-no-such-provider")!=1) return 3;
    int code=pm_inspect_identity(buf,n,"fixture-known-value",&c);
    pm_clear_certificate(&c);
    EVP_MD *blocked=EVP_MD_fetch(NULL,"SHA256",NULL);
    if (blocked) { EVP_MD_free(blocked); return 4; }
    if (code!=PM_ID_UNSUPPORTED) { fprintf(stderr,"Restricted-provider classification: %d\n",code); return 5; }
    puts("PASS: a complete known-password fixture is classified unsupported under an intentionally stricter policy; normal provider restrictions were not reversed.");
    return 0;
}
