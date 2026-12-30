"""Add XCTest-only objects to an ephemeral copy, never to the shipping project."""
import json, pathlib, plistlib, shutil, subprocess, sys
import xml.etree.ElementTree as E
root = pathlib.Path(__file__).resolve().parents[2]
copy = pathlib.Path(sys.argv[1]).resolve()
if copy.parent != root or copy.exists() or not copy.name.startswith("FeatherUISmoke-") or copy.suffix != ".xcodeproj":
    raise SystemExit("expected a new throwaway sibling of Feather.xcodeproj")
shutil.copytree(root/"Feather.xcodeproj",copy)
pbx = copy/"project.pbxproj"
db = json.loads(subprocess.check_output(["/usr/bin/plutil","-convert","json","-o","-",pbx]))
objs = db["objects"]; project = objs[db["rootObject"]]
host = next(k for k,v in objs.items() if v.get("isa")=="PBXNativeTarget" and v["name"]=="Feather")
# Dedicated deterministic ids only in the temporary project.
def ident(n): return "FEEDFACECAFEBABE"+format(n,"08X")
def put(ix, kind, **props):
    k=ident(ix)
    if k in objs: raise ValueError("test object id collision")
    objs[k]=dict(isa=kind,**props)
    return k
source = put(1,"PBXFileReference",lastKnownFileType="sourcecode.swift",path="Tests/SimulatorUI/FeatherSmoke.swift",sourceTree="SOURCE_ROOT")
product = put(2,"PBXFileReference",explicitFileType="wrapper.cfbundle",includeInIndex="0",path="FeatherSmoke.xctest",sourceTree="BUILT_PRODUCTS_DIR")
objs[project["mainGroup"]]["children"].append(source); objs[project["productRefGroup"]]["children"].append(product)
bf=put(3,"PBXBuildFile",fileRef=source)
sources=put(4,"PBXSourcesBuildPhase",buildActionMask="2147483647",files=[bf],runOnlyForDeploymentPostprocessing="0")
frameworks=put(5,"PBXFrameworksBuildPhase",buildActionMask="2147483647",files=[],runOnlyForDeploymentPostprocessing="0")
proxy=put(6,"PBXContainerItemProxy",containerPortal=db["rootObject"],proxyType="1",remoteGlobalIDString=host,remoteInfo="Feather")
dep=put(7,"PBXTargetDependency",target=host,targetProxy=proxy)
configs=[]
for i,mode in enumerate(("Debug","Release"),8):
    configs.append(put(i,"XCBuildConfiguration",name=mode,buildSettings=dict(
        PRODUCT_NAME="FeatherSmoke",PRODUCT_BUNDLE_IDENTIFIER="org.example.feather.ci.Smoke",
        GENERATE_INFOPLIST_FILE="YES",SWIFT_VERSION="5.0",SDKROOT="iphonesimulator",
        IPHONEOS_DEPLOYMENT_TARGET="17.0",SUPPORTED_PLATFORMS="iphonesimulator",
        TARGETED_DEVICE_FAMILY="1",TEST_TARGET_NAME="Feather",SKIP_INSTALL="YES",
        ENABLE_TESTABILITY="YES",LD_RUNPATH_SEARCH_PATHS="$(inherited) @executable_path/Frameworks @loader_path/Frameworks")))
cfg=put(10,"XCConfigurationList",buildConfigurations=configs,defaultConfigurationIsVisible="0",defaultConfigurationName="Debug")
tests=put(11,"PBXNativeTarget",name="FeatherSmoke",productName="FeatherSmoke",productType="com.apple.product-type.bundle.ui-testing",productReference=product,
          buildConfigurationList=cfg,buildPhases=[sources,frameworks],buildRules=[],dependencies=[dep])
project["targets"].append(tests)
project["attributes"].setdefault("TargetAttributes",{})[tests]={"CreatedOnToolsVersion":"26.3","TestTargetID":host}
pbx.write_bytes(plistlib.dumps(db))
scheme=E.Element("Scheme",LastUpgradeVersion="2630",version="1.7")
build=E.SubElement(scheme,"BuildAction",parallelizeBuildables="YES",buildImplicitDependencies="YES")
entry=E.SubElement(E.SubElement(build,"BuildActionEntries"),"BuildActionEntry",
                   buildForTesting="YES",buildForRunning="NO",buildForProfiling="NO",buildForArchiving="NO",buildForAnalyzing="NO")
def ref(parent):
    E.SubElement(parent,"BuildableReference",BuildableIdentifier="primary",BlueprintIdentifier=tests,BuildableName="FeatherSmoke.xctest",
                 BlueprintName="FeatherSmoke",ReferencedContainer="container:"+copy.name)
ref(entry)
t=E.SubElement(scheme,"TestAction",buildConfiguration="Debug",selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB",
               selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB",shouldUseLaunchSchemeArgsEnv="NO",testLanguage="en",testRegion="US")
ref(E.SubElement(E.SubElement(t,"Testables"),"TestableReference",skipped="NO",parallelizable="NO"))
E.ElementTree(scheme).write(copy/"xcshareddata/xcschemes/FeatherSmoke.xcscheme",encoding="utf-8",xml_declaration=True)
