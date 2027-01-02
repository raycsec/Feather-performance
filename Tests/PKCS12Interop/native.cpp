// Load the existing reviewed asset and check its public identity binding;
// never call a signer or inspect an existing account/Keychain.
#include "common.h"
#include "openssl.h"
extern "C" {
#include "PublicSigningMetadata.h"
}
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <openssl/provider.h>
#include <fstream>
#include <iterator>
#include <iostream>
#include <string>
static std::string contents(const std::string& p){std::ifstream f(p,std::ios::binary);return {std::istreambuf_iterator<char>(f),{}};}
static int attempts=0;
// Instrument ONLY the separately compiled pinned donor source. A request for a
// legacy provider is modeled as an unavailable optional module: never load it.
extern "C" OSSL_PROVIDER *p9_donor_provider(OSSL_LIB_CTX *c,const char *name){
    if(!c && name && std::string(name)=="legacy"){++attempts;return OSSL_PROVIDER_load(nullptr,"p9-fixture-intentionally-absent");}
    return nullptr;
}
int main(int argc,char **argv){
    if(argc!=4)return 2;
    ZLog::PrivateScope privateLogs(true); // match reviewed signing; keep the receipt free of ANSI/log prefixes
    const std::string root=argv[1], member=argv[2], mode=argv[3];
    if(mode=="denied" && EVP_set_default_properties(nullptr,"provider=p9-fixture-intentionally-absent")!=1)return 2;
    if(mode!="denied"&&mode!="cold")return 2;
    const std::string pfx=root+"/"+member+".p12", profile=root+"/profile.mobileprovision";
    ZSignAsset a;bool loaded=a.Init("",pfx,profile,"","fixture-passphrase-with-known-value",false,false,false);
    auto identity=contents(pfx),env=contents(profile),pub=contents(root+"/leaf.der");
    PMCertificate leaf={};int state=pm_inspect_identity(reinterpret_cast<const uint8_t*>(identity.data()),identity.size(),"fixture-passphrase-with-known-value",&leaf);
    bool bound=false;
    if(loaded && state==PM_ID_OK){
        uint8_t leafHash[32],profileHash[32];
        if(pm_certificate_digest(reinterpret_cast<const uint8_t*>(pub.data()),pub.size(),leafHash)==1 &&
           pm_profile_digest(reinterpret_cast<const uint8_t*>(env.data()),env.size(),profileHash)==1)
            bound=a.MatchesReview(leafHash,sizeof leafHash,profileHash,sizeof profileHash);
    }
    if(loaded){X509_free(static_cast<X509*>(a.m_x509Cert)); EVP_PKEY_free(static_cast<EVP_PKEY*>(a.m_evpPKey));}
    pm_clear_certificate(&leaf);
    std::cout<<"P9NATIVE "<<loaded<<" "<<state<<" "<<bound<<" "<<attempts<<"\n";
}
