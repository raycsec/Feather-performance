// No developer identity, provisioning profile, or executable to sign. The fixture
// tests the real packaging/manifest boundary; this is not an iOS trust decision.
#include "bundle.h"
#include <cstdio>
#include <fstream>
#include <iostream>
static std::string file(const std::string& p) {
    std::ifstream f(p,std::ios::binary);
    return std::string(std::istreambuf_iterator<char>(f),{});
}
int main(int argc,char** argv) {
    if(argc!=5) return 2;
    const string mode=argv[1], app=argv[2], raw=file(argv[3]);
    jvalue profile;
    if(!profile.read_plist_from_file("%s",argv[4])) return 2;
    ZSignAsset asset;
    asset.m_strProvData=raw;
    asset.m_reviewedConcreteTarget=ZSignAsset::ReviewedConcreteTarget(profile);
    ZBundle bundle;
    bundle.m_strAppFolder=app; bundle.m_pSignAsset=&asset;
    bundle.reviewedProfilePackaging=(mode!="legacy");
    int why=0; string where;
    bundle.reviewedFailure=[&](int code,const string& member){why=code;where=member;};
    if(mode=="legacy" || mode=="entry") {
        std::vector<string> none;
        // Deliberately inert, zero-filled binary: the real SignNode must not
        // report this as signed. The file side effects up to that point matter.
        if(bundle.SignFolder(&asset,app,"","","",none,none,true,false,false,false)) return 3;
        std::cout<<"ENTRY REJECTED reason "<<why<<" member "<<where<<"\n";return 0;
    }
    jvalue tree;
    tree["path"]="/";
    if(!bundle.GetSignFolderInfo(app,tree,true) || !bundle.GetObjectsToSign(app,tree)) return 4;
    if(mode=="cancel") bundle.resourceCancelled=[](){return true;};
    if(!bundle.PrepareReviewedProfile(tree)) {
        std::cout<<"PREPARE REJECTED reason "<<why<<" member "<<where<<"\n";return 0;
    }
    if(mode=="changed") {
        std::ofstream f(app+"/embedded.mobileprovision",std::ios::binary); f<<"changed fixture bytes";
    }
    jvalue manifest;
    if(!bundle.GenerateCodeResources(app,manifest)) return 5;
    if(!bundle.SealsReviewedProfile(manifest)) { std::cout<<"SEAL REJECTED\n";return 0; }
    std::cout<<"SEALED\n"<<manifest.style_write_plist();
}
