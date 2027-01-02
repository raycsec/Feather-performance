// Verify the actual signer's loaded key/leaf after the compatibility context is
// gone. This inert data signature checks key usability, not developer trust.
#include "common.h"
#include "openssl.h"
#include "log.h"
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <openssl/provider.h>
#include <openssl/err.h>
#include <cassert>
#include <fstream>
#include <iterator>
#include <iostream>
#ifdef __APPLE__
#include <dlfcn.h>
#include <sys/stat.h>
#endif

static std::string read(const char *name) {
    std::ifstream f(name, std::ios::binary);
    return {std::istreambuf_iterator<char>(f), {}};
}
static bool globallyAvailable() {
    EVP_CIPHER *c=EVP_CIPHER_fetch(nullptr,"RC2-40-CBC",nullptr);
    bool ok=c!=nullptr; EVP_CIPHER_free(c); ERR_clear_error(); return ok;
}
static bool test(const string& file,const string& password,bool positive) {
    ZLog::PrivateScope privateLogs(true);
    ZSignAsset asset;
    bool opened=asset.Init("",file+".p12","leaf.mobileprovision","",password,false,false,false);
    if(!opened) return !positive && !asset.m_evpPKey && !asset.m_x509Cert;
    if(!positive) return false;
    auto env=read("leaf.mobileprovision"), leaf=read("leaf.der");
    const auto *pos=(const unsigned char *)leaf.data();
    X509 *expected=d2i_X509(nullptr,&pos,leaf.size());
    EVP_PKEY *verify=expected ? X509_get_pubkey(expected) : nullptr;
    unsigned char leafDigest[32],profileDigest[32];
    unsigned int n=0;
    bool ok=expected && verify && X509_digest(expected,EVP_sha256(),leafDigest,&n)==1 && n==32 &&
        EVP_Digest(env.data(),env.size(),profileDigest,&n,EVP_sha256(),nullptr)==1 && n==32 &&
        asset.MatchesReview(leafDigest,32,profileDigest,32);
    leafDigest[0]^=1;
    ok=ok && !asset.MatchesReview(leafDigest,32,profileDigest,32);
    EVP_MD_CTX *sign=EVP_MD_CTX_new(), *check=EVP_MD_CTX_new();
    const unsigned char msg[]="ephemeral Feather identity check";
    std::vector<unsigned char> signature(1024); size_t length=signature.size();
    ok=ok && sign && check && EVP_DigestSignInit(sign,nullptr,EVP_sha256(),nullptr,(EVP_PKEY*)asset.m_evpPKey)==1 &&
        EVP_DigestSign(sign,signature.data(),&length,msg,sizeof(msg))==1 &&
        EVP_DigestVerifyInit(check,nullptr,EVP_sha256(),nullptr,verify)==1 &&
        EVP_DigestVerify(check,signature.data(),length,msg,sizeof(msg))==1;
    string cms;
    // No Apple issuer in this fixture; the production CMS signer must refuse.
    ok=ok && !asset.GenerateCMS("test","test",string(20,'a'),string(32,'b'),cms) && cms.empty();
    EVP_MD_CTX_free(sign); EVP_MD_CTX_free(check); EVP_PKEY_free(verify); X509_free(expected);
    EVP_PKEY_free((EVP_PKEY*)asset.m_evpPKey); X509_free((X509*)asset.m_x509Cert);
    return ok;
}
int main(int argc,char **argv) {
#ifdef __APPLE__
    assert(argc==2);
    Dl_info lib={}; struct stat a={}, b={};
    assert(dladdr(dlsym(RTLD_DEFAULT,"OpenSSL_version"),&lib) && lib.dli_fname &&
           stat(lib.dli_fname,&a)==0 && stat(argv[1],&b)==0 && a.st_dev==b.st_dev && a.st_ino==b.st_ino);
#else
    assert(argc==1); (void)argv;
#endif
    const char *pw="fixture-passphrase-with-known-value";
    assert(!globallyAvailable());
    for(const char *f:{"old","aes-key"}) {
        assert(test(f,pw,true));
        assert(test(f,"wrong-fixed-value",false));
        assert(test(f,string(pw)+string("\0suffix",7),false));
        assert(!globallyAvailable());
    }
    for(const char *f:{"trailing","damaged","missing-mac","cert-only","ambiguous"}) assert(test(f,pw,false));
    // Even an explicit policy that still allows SHA1/SHA256, DES3, RSA, and AES
    // disallows the fallback. Do not just detect a broken MAC under a null provider.
    assert(EVP_set_default_properties(nullptr,"provider=default")==1);
    assert(test("old",pw,false) && !globallyAvailable());
    std::cout<<"PASS: ZSignAsset.Init + MatchesReview + valid inert signature with both loaded keys; incorrect password, substituted leaf, damaged/no MAC, ambiguity and explicit policy refused; caller RC2 availability unchanged. "<<OpenSSL_version(OPENSSL_VERSION)<<"\n";
}
