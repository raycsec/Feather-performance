#include "bundle.h"
#include <cassert>
#include <fstream>
#include <sys/stat.h>
// No key or trusted profile. Run the real bundle entry point on our own empty
// bundle. Its metadata refusal precedes executable signing and must not vanish.
int main(int argc, char **argv) {
    assert(argc == 2);
    const string app=string(argv[1])+"/Empty.app";
    assert(mkdir(app.c_str(),0700)==0);
    ofstream(app+"/Info.plist") << "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict></dict></plist>";
    ZSignAsset synthetic; ZBundle b; int observed=0; string member;
    b.reviewedFailure=[&](int code,const string& path){++observed;assert(code==1);member=path;};
    assert(!b.SignFolder(&synthetic,app,"","","",{}, {},true,false,false,false));
    assert(observed==1 && member=="Info.plist");
    b.reviewedFailure=[&](int code,const string& path){assert(code==4 && path=="PlugIns/Widget.appex/Widget");};
    assert(!b.NoteReviewedFailure(4,"PlugIns/Widget.appex","Widget"));
    fprintf(stderr,"PASS: real SignFolder refuses empty synthetic app metadata and reports exact relative member, no signer materials or raw log routing.\n");
}
