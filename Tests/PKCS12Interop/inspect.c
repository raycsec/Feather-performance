// Reads ONLY the run.sh-generated control selected by the harness, with a single fixed fixture credential.
#include "PublicSigningMetadata.h"
#include <openssl/opensslv.h>
#include <openssl/crypto.h>
#include <openssl/provider.h>
#include <openssl/evp.h>
#include <stdio.h>
#ifdef __APPLE__
#include <dlfcn.h>
#endif
#include <stdlib.h>
#include <string.h>
int main(int argc,char **argv) {
#ifdef __APPLE__
    if(argc==2 && !strcmp(argv[1],"loaded-library")) {
        Dl_info info={0};
        void *runtime=dlsym(RTLD_DEFAULT,"OpenSSL_version");
        if(!runtime||!dladdr(runtime,&info)||!info.dli_fname)return 3;
        puts(info.dli_fname);return 0;
    }
#endif
    if(argc==2 && !strcmp(argv[1],"version")) { puts(OpenSSL_version(OPENSSL_VERSION));return 0; }
    int detail=argc==5 && !strcmp(argv[4],"stage");
    if (argc!=4 && !detail) return 2;
    if (!strcmp(argv[1],"absent-first")) {
        // Exercise the documented load-order semantics without loading ANY
        // legacy provider. Never change another application's library context.
        if(OSSL_PROVIDER_load(NULL,"p9-fixture-intentionally-absent"))return 2;
    } else if (!strcmp(argv[1],"policy-denies")) {
        if(!EVP_set_default_properties(NULL,"provider=p9-fixture-intentionally-absent")) return 2;
    } else if(strcmp(argv[1],"untouched"))return 2;
    FILE *f=fopen(argv[2],"rb");if(!f)return 2;
    unsigned char data[32768];size_t n=fread(data,1,sizeof data,f);int complete=feof(f)&&!ferror(f);fclose(f);
    if(!complete||!n)return 2;
    // No password/identity/path is included in the result.
    PMCertificate leaf={0};
    int shape=pm_public_container_kind(data,n);
    const char *pw=!strcmp(argv[3],"correct")?"fixture-passphrase-with-known-value":
                  !strcmp(argv[3],"published-v3-certs-test")?"v3-certs":"intentionally-not-the-fixture-value";
    PMProtectionIssue issue={0};
    int rc=pm_inspect_identity_detail(data,n,pw,&leaf,detail?&issue:NULL);
    if(detail){printf("%d %d %u\n",rc,issue.stage,(unsigned)issue.declared);pm_clear_certificate(&leaf);return 0;}
    printf("%d %d %s\n",shape,rc,rc==PM_ID_OK?leaf.sha256:"-");pm_clear_certificate(&leaf);return 0;
}
