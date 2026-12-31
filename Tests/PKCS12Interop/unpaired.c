// Creates an intentionally unusable *new* authenticated fixture from this
// harness's generated test key and disjoint CA. No signing or installation.
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <fcntl.h>
int main(int argc,char **argv){
    if(argc!=2 || chdir(argv[1])!=0)return 2;
    BIO *kb=BIO_new_file("leaf.key","rb"), *cb=BIO_new_file("issuer.pem","rb");
    EVP_PKEY *key=kb?PEM_read_bio_PrivateKey(kb,NULL,NULL,NULL):NULL;X509 *unrelated=cb?PEM_read_bio_X509(cb,NULL,NULL,NULL):NULL;
    BIO_free(kb); BIO_free(cb);
    STACK_OF(X509) *extra=sk_X509_new_null();
    if(!key||!unrelated||!extra||X509_check_private_key(unrelated,key)==1||!sk_X509_push(extra,unrelated))return 2;
    PKCS12 *p=PKCS12_create("fixture-passphrase-with-known-value","fixture",key,NULL,extra,NID_aes_256_cbc,NID_aes_256_cbc,100000,100000,0);
    int fd=p?open("no-paired-leaf.p12",O_CREAT|O_EXCL|O_WRONLY,0600):-1;
    FILE *f=fd>=0?fdopen(fd,"wb"):NULL;
    int ok=f&&PKCS12_mac_present(p)&&i2d_PKCS12_fp(f,p)==1;
    if(f)fclose(f);else if(fd>=0)close(fd);
    PKCS12_free(p);sk_X509_pop_free(extra,X509_free);EVP_PKEY_free(key);return ok?0:1;
}
