"""Make a disposable test-only Xcode simulator host, using the project's exact sources and pinned OpenSSL.
No new SPM resolution, manual authorization entitlements, signing-team credentials, or shipped test hooks.
"""
import hashlib,json,os,pathlib,plistlib,platform,subprocess
P=pathlib.Path
ROOT=P(__file__).resolve().parents[2]
def git(path,*args):
    return subprocess.check_output(['git','-C',str(path),*args])
def require(value,why):
    if not value: raise ValueError(why)
def quote(x):return json.dumps(str(x))
def configure(base,spm,bundle,source):
    require(git(ROOT,'rev-parse','HEAD').decode().strip()==source,'changed source')
    pins=json.loads((ROOT/'Feather.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved').read_text())['pins']
    pin=[p['state']['revision'] for p in pins if p['identity']=='openssl']
    paths=list(spm.glob('checkouts/*/Frameworks/OpenSSL.xcframework/Info.plist'))
    require(len(pin)==len(paths)==1,'resolved pinned OpenSSL xcframework is required')
    xc=paths[0].parent.resolve();checkout=xc.parent.parent
    require(git(checkout,'rev-parse','HEAD').decode().strip()==pin[0] and not
            git(checkout,'status','--porcelain','--untracked-files=no','--','Frameworks/OpenSSL.xcframework'),'changed OpenSSL checkout')
    specs=[v for v in plistlib.loads((xc/'Info.plist').read_bytes())['AvailableLibraries'] if
        v.get('SupportedPlatform')=='ios' and v.get('SupportedPlatformVariant')=='simulator' and
        v.get('LibraryPath')=='OpenSSL.framework' and platform.machine() in v.get('SupportedArchitectures', [])]
    require(len(specs)==1 and P(specs[0]['LibraryIdentifier']).name==specs[0]['LibraryIdentifier'],'wrong simulator slice')
    headers=xc/specs[0]['LibraryIdentifier']/'OpenSSL.framework/Headers'
    if (headers/'openssl/cms.h').is_file(): headers=headers/'openssl'
    require((headers/'cms.h').is_file(),'pinned OpenSSL headers not found')
    fw=xc/specs[0]['LibraryIdentifier']/'OpenSSL.framework'
    (base/'Headers').mkdir();(base/'Headers/openssl').symlink_to(headers,target_is_directory=True)
    (base/'Module').mkdir();csrc='SigningReviewKit/Sources/PublicSigningMetadata'
    (base/'Module/PublicSigningMetadata.h').write_bytes(git(ROOT,'show',source+':'+csrc+'/include/PublicSigningMetadata.h'))
    (base/'Module/module.modulemap').write_text('module PublicSigningMetadata { header "PublicSigningMetadata.h" export * }\n')
    relative=sorted(git(ROOT,'ls-tree','-r','--name-only',source,'Feather/Backend/SigningReview').decode().splitlines())
    relative=[s for s in relative if s.endswith('.swift')]
    files=relative+['Feather/Utilities/AnyCodable.swift','Feather/Utilities/CertificateReader/CertificateReader.swift',
                   'Feather/Utilities/CertificateReader/Models/CertificateModel.swift','Feather/Backend/Security/PrivateMaterialStore.swift','Feather/Backend/Security/CertificateSecret.swift','Feather/Backend/Operations/JobAdmission.swift',
                   csrc+'/metadata.c','Tests/IdentityKeychainApple/FixtureReview.swift','Tests/IdentityKeychainApple/P9FixtureReview.swift','Tests/IdentityKeychainApple/Probe.swift']
    # The test never substitutes a mock, edited source file, or fake Security service.
    (base/'Source').mkdir()
    require(len({P(x).name for x in files})==len(files),'source file name collision')
    for x in files:(base/'Source'/P(x).name).write_bytes(git(ROOT,'show',source+':'+x))
    # Keep the private sibling header with metadata.c, including when replaying
    # older commits that used no adapter. A missing required header cannot compile.
    sibling=csrc+'/PKCS12CertificateSafe.h'
    if git(ROOT,'ls-tree','--name-only',source,sibling).strip():
        (base/'Source'/P(sibling).name).write_bytes(git(ROOT,'show',source+':'+sibling))
    # Stable local PBX IDs, never any keychain ID.
    ident=lambda s:hashlib.sha256(s.encode()).hexdigest()[:24].upper()
    obj=[]
    def add(k,s):obj.append(f'{ident(k)} = {{ {s} }};')
    def seq(*keys):return '('+','.join(ident(k) for k in keys)+')'
    for f in files:
        name=P(f).name
        add('ref'+name,'isa = PBXFileReference; lastKnownFileType = '+('sourcecode.c.c' if name.endswith('.c') else 'sourcecode.swift')+'; path = '+quote('Source/'+name)+'; sourceTree = SOURCE_ROOT;')
        add('src'+name,'isa = PBXBuildFile; fileRef = '+ident('ref'+name)+';')
    add('product','isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = IdentityProbe.app; sourceTree = BUILT_PRODUCTS_DIR;')
    add('framework','isa = PBXFileReference; lastKnownFileType = wrapper.framework; path = '+quote(fw)+'; sourceTree = "<absolute>";')
    add('fwlink','isa = PBXBuildFile; fileRef = '+ident('framework')+';')
    add('fwembed','isa = PBXBuildFile; fileRef = '+ident('framework')+'; settings = { ATTRIBUTES = (CodeSignOnCopy,RemoveHeadersOnCopy); };')
    add('group','isa = PBXGroup; children = '+seq(*['ref'+P(f).name for f in files],'framework','products')+'; sourceTree = "<group>";')
    add('products','isa = PBXGroup; children = '+seq('product')+'; name = Products; sourceTree = "<group>";')
    add('sources','isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+seq(*['src'+P(f).name for f in files])+'; runOnlyForDeploymentPostprocessing = 0;')
    add('frameworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = '+seq('fwlink')+'; runOnlyForDeploymentPostprocessing = 0;')
    add('embed','isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 10; files = '+seq('fwembed')+'; name = "Embed Frameworks"; runOnlyForDeploymentPostprocessing = 0;')
    add('project-config','isa = XCBuildConfiguration; name = Release; buildSettings = { CLANG_ENABLE_MODULES = YES; IPHONEOS_DEPLOYMENT_TARGET = 16.0; SDKROOT = iphonesimulator; SWIFT_VERSION = 5.0; };')
    add('app-config','isa = XCBuildConfiguration; name = Release; buildSettings = { PRODUCT_NAME = IdentityProbe; PRODUCT_BUNDLE_IDENTIFIER = '+quote(bundle)+'; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_UILaunchScreen_Generation = YES; INFOPLIST_KEY_UIApplicationSceneManifest_Generation = NO; CURRENT_PROJECT_VERSION = 1; MARKETING_VERSION = 1.0; TARGETED_DEVICE_FAMILY = 1; LD_RUNPATH_SEARCH_PATHS = ("$(inherited)", "@executable_path/Frameworks"); FRAMEWORK_SEARCH_PATHS = ("$(inherited)", '+quote(fw.parent)+'); HEADER_SEARCH_PATHS = ("$(SRCROOT)/Module","$(SRCROOT)/Headers"); SWIFT_INCLUDE_PATHS = "$(SRCROOT)/Module"; SUPPORTED_PLATFORMS = iphonesimulator; };')
    for level in ('project','app'):
        add(level+'-list','isa = XCConfigurationList; buildConfigurations = '+seq(level+'-config')+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
    add('target','isa = PBXNativeTarget; buildConfigurationList = '+ident('app-list')+'; buildPhases = '+seq('sources','frameworks','embed')+'; buildRules = (); dependencies = (); name = IdentityProbe; productName = IdentityProbe; productReference = '+ident('product')+'; productType = "com.apple.product-type.application";')
    add('project','isa = PBXProject; attributes = { LastUpgradeCheck = 2630; }; buildConfigurationList = '+ident('project-list')+'; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en,Base); mainGroup = '+ident('group')+'; productRefGroup = '+ident('products')+'; projectDirPath = ""; projectRoot = ""; targets = '+seq('target')+';')
    p=base/'IdentityProbe.xcodeproj';p.mkdir()
    (p/'project.pbxproj').write_text('// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(obj)+'\n}; rootObject = '+ident('project')+'; }\n')
    return p
