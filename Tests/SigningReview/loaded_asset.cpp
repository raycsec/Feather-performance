// Exercise the exact public-value guard on the actual parsed asset. Never calls a signer.
#include "common.h"
#include "openssl.h"
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <fstream>
#include <iterator>
static string read(const string& p) { std::ifstream f(p,std::ios::binary); return string(std::istreambuf_iterator<char>(f),{}); }
int main(int argc,char**argv) {
    if (argc!=2) return 2;
    string root=string(argv[1])+"/", env=read(root+"live.mobileprovision"), selected=read(root+"Selected.der");
    uint8_t leaf[32], profile[32]; unsigned int n=0;
    if (EVP_Digest(selected.data(),selected.size(),leaf,&n,EVP_sha256(),NULL)!=1 || n!=32 ||
        EVP_Digest(env.data(),env.size(),profile,&n,EVP_sha256(),NULL)!=1 || n!=32) return 2;
    for (auto pair:{std::make_pair("live","local"),std::make_pair("mismatch","local"),std::make_pair("live","other")}) {
        ZSignAsset a;
        if (!a.Init("",root+pair.second+".p12",root+pair.first+".mobileprovision","","",false,false,false)) return 3;
        const bool expected=string(pair.first)=="live" && string(pair.second)=="local";
        const bool actual=a.MatchesReview(leaf,sizeof(leaf),profile,sizeof(profile));
        if (actual!=expected || a.MatchesReview(leaf,31,profile,32)) return 4;
        // Upstream loader leaves ownership with the completed operation.
        X509_free(static_cast<X509*>(a.m_x509Cert)); EVP_PKEY_free(static_cast<EVP_PKEY*>(a.m_evpPKey));
    }
    puts("PASS: actual native loaded certificate+CMS pair accepted; substituted PKCS12 leaf or CMS envelope rejected before signing.");
}
