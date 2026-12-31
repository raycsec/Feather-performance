// Read only. Call the same pinned source's discovery stages; never invoke SignFolder or a signature writer.
#include "bundle.h"
#include <iostream>
int main(int argc,char**argv){
    if(argc!=3) return 2;
    const string root=argv[1]; ZBundle b; b.m_strAppFolder=root;
    jvalue tree,out;tree["path"]="/";
    const bool described=b.GetSignFolderInfo(root,tree,true);
    const bool enumerated=described && b.GetObjectsToSign(root,tree);
    out["described"]=described;out["enumerated"]=enumerated;
    if(described)out["root"]=tree["bundle_id"];
    out["folders"]=jvalue(jvalue::E_ARRAY);out["files"]=jvalue(jvalue::E_ARRAY);
    for(size_t i=0;i<tree["folders"].size();++i){
        jvalue e;e["id"]=tree["folders"][i]["bundle_id"];e["path"]=tree["folders"][i]["path"];out["folders"].push_back(e);
    }
    for(size_t i=0;i<tree["files"].size();++i) out["files"].push_back(tree["files"][i]);
#ifdef REVIEWED_SHAPE
    jvalue metadata;
    if(!metadata.read_plist_from_file("%s",argv[2]))return 3;
    // This is the engine's strict public-metadata gate, not a credential or an issued profile.
    // Its return does not claim that its separate profile, leaf, storage, signing or install gates passed.
    out["concreteClaimTarget"]=ZSignAsset::ReviewedConcreteTarget(metadata);
#endif
    std::cout<<out.write()<<std::endl;
    return 0;
}
