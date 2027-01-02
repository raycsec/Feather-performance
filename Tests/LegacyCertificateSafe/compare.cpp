// Same original input in two builds. Only statuses and Boolean comparisons leave the probe.
#include "common.h"
#include "openssl.h"
#include "log.h"
extern "C" {
#include "PublicSigningMetadata.h"
}
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <fstream>
#include <iostream>
#include <iterator>

static string bytes(const string& f) {
    std::ifstream stream(f, std::ios::binary);
    return {std::istreambuf_iterator<char>(stream), {}};
}
int main(int argc, char **argv) {
    if (argc != 1) return 2;
    (void)argv;
    ZLog::PrivateScope quiet(true);
    string leaf=bytes("leaf.der"), env=bytes("leaf.mobileprovision"), hex=bytes("leaf.sha256");
    uint8_t leafHash[32],profileHash[32];
    if (!pm_certificate_digest((const uint8_t*)leaf.data(),leaf.size(),leafHash) ||
        !pm_profile_digest((const uint8_t*)env.data(),env.size(),profileHash)) return 3;
    for(const char* f:{"old.p12","aes-key.p12"}) {
        string pfx=bytes(f);
        for(const char* pw:{"fixture-passphrase-with-known-value","known-wrong-value"}) {
            ZSignAsset a;
            PMCertificate cert={};
            int status=pm_inspect_identity((const uint8_t*)pfx.data(),pfx.size(),pw,&cert);
            bool exact=status==PM_ID_OK && cert.sha256 && hex==cert.sha256;
            bool loaded=a.Init("",f,"leaf.mobileprovision","",pw,false,false,false);
            bool bound=loaded && a.MatchesReview(leafHash,sizeof leafHash,profileHash,sizeof profileHash);
            std::cout <<status<<" "<<exact<<" "<<loaded<<" "<<bound<<"\n";
            pm_clear_certificate(&cert);
            X509_free((X509*)a.m_x509Cert); EVP_PKEY_free((EVP_PKEY*)a.m_evpPKey);
        }
    }
}
