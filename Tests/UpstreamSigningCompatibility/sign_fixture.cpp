// Native dependency only, for ephemeral inert, locally authored test inputs.
// Ad hoc has no signing identity and is NOT a product signing workflow.
#include "bundle.h"
#include <iostream>
int main(int argc,char** argv) {
    if(argc != 3) return 2;
    const string mode=argv[1], app=argv[2];
    ZSignAsset a;
    bool loaded=false;
    if(mode=="adhoc" || mode=="reviewed-noidentity")
        loaded=a.Init("","","","","",true,false,false);
    else return 2;
    ZBundle b;
#ifdef REVIEWED_SHAPE
    b.reviewedProfilePackaging=mode=="reviewed-noidentity";
#else
    if(mode=="reviewed-noidentity") return 2;
#endif
    const std::vector<string> none;
    bool signedResult=loaded && b.SignFolder(&a,app,"","","",none,none,true,false,false,false);
    std::cout<<"FIXTURE_RESULT "<<loaded<<" "<<signedResult<<std::endl;
    return 0;
}
