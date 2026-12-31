// Construct only a new empty synthetic PFX, not an identity. It authenticates
// a negative test: an unknown content-encryption declaration plus a separate
// real modern empty safe. No input file, old cipher or existing MAC is used.
#include <openssl/pkcs12.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
static int make_case(const char *name,int iterations,int pbmac1) {
    const char *pw="fixture-passphrase-with-known-value";
    int ok=0,fd=-1;
    PKCS12 *p=NULL;FILE *f=NULL;
    STACK_OF(PKCS12_SAFEBAG) *empty=sk_PKCS12_SAFEBAG_new_null();
    STACK_OF(PKCS7) *s=sk_PKCS7_new_null();
    PKCS7 *unknown=PKCS7_new(),*modern=NULL;
    if(!empty||!s||!unknown||!PKCS7_set_type(unknown,NID_pkcs7_encrypted))goto end;
    PKCS7_ENC_CONTENT *info=unknown->d.encrypted->enc_data;
    ASN1_OBJECT *fake=OBJ_txt2obj("1.3.6.1.4.1.55555.10.101",1);
    if(!fake || !X509_ALGOR_set0(info->algorithm,fake,V_ASN1_NULL,NULL))goto end;
    if(!info->enc_data && !(info->enc_data=ASN1_OCTET_STRING_new()))goto end;
    if(!ASN1_OCTET_STRING_set(info->enc_data,(const unsigned char*)"dummy",5)||!sk_PKCS7_push(s,unknown))goto end;
    unknown=NULL;
    modern=PKCS12_pack_p7encdata(NID_aes_256_cbc,pw,-1,NULL,0,100000,empty);
    if(!modern||!sk_PKCS7_push(s,modern))goto end;
    modern=NULL;
    p=PKCS12_add_safes(s,NID_pkcs7_data);
    if(!p)goto end;
    if(pbmac1) {
#if OPENSSL_VERSION_NUMBER >= 0x30400000L
        if(!PKCS12_set_pbmac1_pbkdf2(p,pw,-1,NULL,16,iterations,EVP_sha256(),NULL))goto end;
#else
        goto end;
#endif
    } else if(!PKCS12_set_mac(p,pw,-1,NULL,0,iterations,EVP_sha256()))goto end;
    if(PKCS12_verify_mac(p,pw,-1)!=1)goto end;
    fd=open(name,O_CREAT|O_EXCL|O_WRONLY,0600);
    if(fd<0||!(f=fdopen(fd,"wb")))goto end;
    ok=i2d_PKCS12_fp(f,p)==1;
end:
    if(f){if(fclose(f)!=0)ok=0;}else if(fd>=0)close(fd);
    PKCS12_free(p);PKCS7_free(modern);PKCS7_free(unknown);sk_PKCS7_pop_free(s,PKCS7_free);
    sk_PKCS12_SAFEBAG_pop_free(empty,PKCS12_SAFEBAG_free);
    return ok?0:1;
}
int main(int argc,char **argv) {
    if(argc!=2 || chdir(argv[1])!=0)return 2;
    if(make_case("authenticated-content-unavailable.p12",100000,0) ||
       make_case("diagnostic-budget.p12",250001,0))return 1;
#if OPENSSL_VERSION_NUMBER >= 0x30400000L
    if(make_case("pbmac1-authenticated-content-unavailable.p12",100000,1))return 1;
#endif
    return 0;
}
