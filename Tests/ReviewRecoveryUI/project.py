"""Generate a private, package-manager-free, two-target Xcode simulator project."""
import hashlib
import json
import plistlib
import shutil
from pathlib import Path
from xml.etree import ElementTree as E

APP_ID = "org.example.feather.fixture.review-recovery"
APP = "ReviewFixture"
TEST = "ReviewHarnessUI"
SWIFT = [
    "Feather/Backend/SigningReview/ProvisionReview.swift",
    "Feather/Backend/SigningReview/ReviewTargets.swift",
    "Feather/Backend/SigningReview/PublicSigningInputs.swift",
    "Feather/Backend/SigningReview/SigningIdentityProblem.swift",
    "Feather/Backend/SigningReview/SigningConsent.swift",
    "Feather/Backend/SigningReview/CredentialRecovery.swift",
    "Feather/Backend/SigningReview/SigningJobPhases.swift",
    "Feather/Views/Signing/SigningCredentialRepairForm.swift",
    "Feather/Views/Signing/SignatureReviewView.swift",
]
KIT = "SigningReviewKit/Sources/PublicSigningMetadata"

def project(root, out, framework, dynamic):
    out=Path(out); root=Path(root)
    proj=out/"Recovery.xcodeproj"; proj.mkdir()
    source=out/"Sources"; source.mkdir()
    def copy(rel):
        p=root/rel; dst=source/p.name
        shutil.copyfile(p,dst); return dst
    src=[copy(rel) for rel in SWIFT]+[copy(f"{KIT}/metadata.c"),copy("Tests/ReviewRecoveryUI/Host.swift")]
    copy(f"{KIT}/PKCS12CertificateSafe.h")
    test=copy("Tests/ReviewRecoveryUI/UI.swift")
    module=out/"include"; module.mkdir()
    shutil.copyfile(root/KIT/"include/PublicSigningMetadata.h",module/"PublicSigningMetadata.h")
    (module/"module.modulemap").write_text('module PublicSigningMetadata { header "PublicSigningMetadata.h" export * }\n')
    headers=framework/"Headers"
    # The header layout is different between releases; select the actual CMS + EVP directory.
    candidates=[p for p in (headers,headers/"openssl") if (p/"cms.h").is_file() and (p/"evp.h").is_file()]
    if len(candidates)!=1: raise ValueError("missing/ambiguous verified simulator framework headers")
    (module/"openssl").symlink_to(candidates[0],target_is_directory=True)

    objects={}
    def ident(key):return hashlib.sha256(key.encode()).hexdigest()[:24].upper()
    def put(key,kind,**props):
        uid=ident(key)
        if uid in objects:raise ValueError("duplicate project object")
        objects[uid]={"isa":kind,**props};return uid
    def ref(name,kind,path=None):
        return put("ref/"+name,"PBXFileReference",lastKnownFileType=kind,name=name,path=path or name,sourceTree="SOURCE_ROOT")
    def build(name,ref,**props):return put("bf/"+name,"PBXBuildFile",fileRef=ref,**props)
    files=[]
    def refbuild(path,kind):
        r=ref(path.name,kind,str(path.relative_to(out)));files.append(r);return build(path.name,r)
    sources=[refbuild(p,"sourcecode.c.c" if p.suffix==".c" else "sourcecode.swift") for p in src]
    testb=refbuild(test,"sourcecode.swift")
    catalog=copy("Feather/Resources/SigningReview.xcstrings")
    resources=[refbuild(catalog,"text.json.xcstrings"),refbuild(out/"allow.mobileprovision","file"),refbuild(out/"supplied.p12","file")]
    # Link ONLY the package slice already resolved by this repository's normal CI.
    fw=put("framework","PBXFileReference",lastKnownFileType="wrapper.framework",name="OpenSSL.framework",
           path=str(framework.absolute()),sourceTree="<absolute>")
    files.append(fw)
    def phase(key,kind,items,**kw):
        return put(key,kind,buildActionMask=2147483647,runOnlyForDeploymentPostprocessing=0,files=items,**kw)
    appPhases=[phase("appsources","PBXSourcesBuildPhase",sources),phase("appframeworks","PBXFrameworksBuildPhase",[build("openssl",fw)]),
               phase("appresources","PBXResourcesBuildPhase",resources)]
    if dynamic:appPhases.append(phase("embed","PBXCopyFilesBuildPhase",[build("embed-openssl",fw,settings={"ATTRIBUTES":["CodeSignOnCopy","RemoveHeadersOnCopy"]})],
                                      dstPath="",dstSubfolderSpec=10,name="Embed fixture framework"))
    testPhases=[phase("testsources","PBXSourcesBuildPhase",[testb]),phase("testframeworks","PBXFrameworksBuildPhase",[]),phase("testresources","PBXResourcesBuildPhase",[])]
    def product(name,kind):
        return put("product/"+name,"PBXFileReference",explicitFileType=kind,path=name,sourceTree="BUILT_PRODUCTS_DIR")
    hostFile=product(APP+".app","wrapper.application")
    testFile=product(TEST+".xctest","wrapper.cfbundle")
    common={"SDKROOT":"iphonesimulator","SUPPORTED_PLATFORMS":"iphonesimulator","IPHONEOS_DEPLOYMENT_TARGET":"17.0",
            "TARGETED_DEVICE_FAMILY":"1","SWIFT_VERSION":"5.0","CLANG_ENABLE_MODULES":"YES",
            "GENERATE_INFOPLIST_FILE":"YES","CODE_SIGN_STYLE":"Manual","CODE_SIGN_IDENTITY":"-","ENABLE_USER_SCRIPT_SANDBOXING":"YES",
            "MARKETING_VERSION":"1","CURRENT_PROJECT_VERSION":"1","SWIFT_ACTIVE_COMPILATION_CONDITIONS":"DEBUG"}
    def config(key,settings):
        c=put(key+"debug","XCBuildConfiguration",name="Debug",buildSettings=settings)
        return put(key+"list","XCConfigurationList",buildConfigurations=[c],defaultConfigurationIsVisible=0,defaultConfigurationName="Debug")
    hostCfg=config("host",{**common,"PRODUCT_NAME":APP,"PRODUCT_BUNDLE_IDENTIFIER":APP_ID,
            "INFOPLIST_KEY_UILaunchScreen_Generation":"YES","INFOPLIST_KEY_UIApplicationSceneManifest_Generation":"YES",
            "SWIFT_INCLUDE_PATHS":['"$(SRCROOT)/include"'],"HEADER_SEARCH_PATHS":['"$(SRCROOT)/include"'],
            "FRAMEWORK_SEARCH_PATHS":['$(inherited)','"'+str(framework.parent)+'"'],
            "LD_RUNPATH_SEARCH_PATHS":["$(inherited)","@executable_path/Frameworks"],
            "SWIFT_EMIT_LOC_STRINGS":"NO","SWIFT_STRICT_CONCURRENCY":"minimal"})
    testsCfg=config("tests",{**common,"PRODUCT_NAME":TEST,"PRODUCT_BUNDLE_IDENTIFIER":APP_ID+".uitests",
            "TEST_TARGET_NAME":APP,"SKIP_INSTALL":"YES","LD_RUNPATH_SEARCH_PATHS":["$(inherited)","@executable_path/Frameworks","@loader_path/Frameworks"]})
    host=put("host","PBXNativeTarget",name=APP,productName=APP,productType="com.apple.product-type.application",
             buildConfigurationList=hostCfg,buildPhases=appPhases,dependencies=[],buildRules=[],productReference=hostFile)
    pid=ident("project")
    proxy=put("proxy","PBXContainerItemProxy",containerPortal=pid,proxyType=1,remoteGlobalIDString=host,remoteInfo=APP)
    dep=put("dependency","PBXTargetDependency",target=host,targetProxy=proxy)
    tests=put("tests","PBXNativeTarget",name=TEST,productName=TEST,productType="com.apple.product-type.bundle.ui-testing",buildConfigurationList=testsCfg,
              buildPhases=testPhases,dependencies=[dep],buildRules=[],productReference=testFile)
    products=put("products","PBXGroup",children=[hostFile,testFile],name="Products",sourceTree="<group>")
    group=put("group","PBXGroup",children=files+[products],sourceTree="<group>")
    put("project","PBXProject",attributes={"LastUpgradeCheck":"2630","TargetAttributes":{tests:{"TestTargetID":host}}},
        buildConfigurationList=config("project",{"ALWAYS_SEARCH_USER_PATHS":"NO","CLANG_ENABLE_OBJC_ARC":"YES"}),
        compatibilityVersion="Xcode 14.0",developmentRegion="en",knownRegions=["en","Base"],mainGroup=group,
        productRefGroup=products,projectDirPath="",projectRoot="",targets=[host,tests])
    (proj/"project.pbxproj").write_bytes(plistlib.dumps({"archiveVersion":"1","objectVersion":"56","classes":{},"objects":objects,"rootObject":pid}))
    scheme=E.Element("Scheme",LastUpgradeVersion="2630",version="1.7")
    buildAction=E.SubElement(scheme,"BuildAction",parallelizeBuildables="YES",buildImplicitDependencies="YES")
    es=E.SubElement(buildAction,"BuildActionEntries")
    def link(parent,uid,name,basename):
        E.SubElement(parent,"BuildableReference",BuildableIdentifier="primary",BlueprintIdentifier=uid,BuildableName=basename,
                     BlueprintName=name,ReferencedContainer="container:Recovery.xcodeproj")
    for uid,name,basename in ((host,APP,APP+".app"),(tests,TEST,TEST+".xctest")):
        entry=E.SubElement(es,"BuildActionEntry",buildForTesting="YES",buildForRunning="NO",buildForProfiling="NO",buildForArchiving="NO",buildForAnalyzing="NO")
        link(entry,uid,name,basename)
    testAction=E.SubElement(scheme,"TestAction",buildConfiguration="Debug",selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB",
                            selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB",shouldUseLaunchSchemeArgsEnv="NO",testLanguage="en",testRegion="US")
    link(E.SubElement(E.SubElement(testAction,"Testables"),"TestableReference",skipped="NO",parallelizable="NO"),tests,TEST,TEST+".xctest")
    dst=proj/"xcshareddata/xcschemes";dst.mkdir(parents=True);E.ElementTree(scheme).write(dst/"Recovery.xcscheme",encoding="utf-8",xml_declaration=True)
    return proj
