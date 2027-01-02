"""Apple simulator acceptance. No backend hooks; no signing keys or private documents."""
import argparse, contextlib, hashlib, importlib.util, json, os, pathlib, plistlib, re, sqlite3, subprocess, sys, tempfile, time, uuid
P = pathlib.Path
ROOT = P(__file__).resolve().parents[2]
AUT = 'com.raysec.feather'
SHELF = 'org.example.feather.picker-shelf'
RUNNER = 'org.example.feather.ci.Smoke.xctrunner'
METHOD = 'testP13ExternalLocalOpenResultAndPersistence'
class Failure(Exception): pass

def require(ok, label):
    if not ok: raise Failure(label)
def tool(*args, limit=120, stage='command'):
    try: r = subprocess.run(list(map(str,args)), text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=limit)
    except subprocess.TimeoutExpired: raise Failure(stage+'-timeout') from None
    if r.returncode: raise Failure(stage+'-failed')
    return r.stdout.strip()
def module(name, path):
    spec=importlib.util.spec_from_file_location(name,path)
    m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m
gate=module('p13_gate',ROOT/'Tests/P2UI/gate.py')
shelf=module('p13_shelf',ROOT/'Tests/LocalFilesHandoff/shelf_ready.py')

def build_shelf(tmp):
    app=tmp/'FixtureShelf.app'; app.mkdir()
    (app/'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleExecutable='FixtureShelf', CFBundleIdentifier=SHELF, CFBundleName='Feather Test Source',
        CFBundleDisplayName='Feather Test Source', CFBundleVersion='1', CFBundleShortVersionString='1.0',
        CFBundlePackageType='APPL', CFBundleInfoDictionaryVersion='6.0', UIDeviceFamily=[1,2],
        MinimumOSVersion='16.0', CFBundleSupportedPlatforms=['iPhoneSimulator'], LSRequiresIPhoneOS=True,
        UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True, UILaunchScreen={})))
    tool('xcrun','--sdk','iphonesimulator','clang','-target','x86_64-apple-ios16.0-simulator','-fobjc-arc',
         '-framework','UIKit','-framework','Foundation',ROOT/'Tests/LocalFilesHandoff/FixtureShelf.m','-o',app/'FixtureShelf',
         stage='build-external-simulator-app')
    tool('codesign','--force','--sign','-','--timestamp=none',app,stage='seal-simulator-fixture')
    tool('codesign','--verify','--strict',app,stage='verify-simulator-fixture')
    return app

def seed_external(root):
    dest=gate.native.safe(root,root/'Documents/Downloads')
    dest.mkdir(mode=0o700,exist_ok=False)
    good=dest/'Feather-QA-Local-Tide.ipa'; bad=dest/'Feather-QA-Broken.ipa'
    gate.seed.fixture(good,['CI Local Fixture'])
    bad.write_bytes(b'synthetic negative control, not a ZIP\n'); bad.chmod(0o444)
    for p in [good,bad]: require(p.is_file() and not p.is_symlink(),'bad-fixture')
    case=('external',good.name,gate.SMALL[2],gate.SMALL[3],gate.SMALL[4])
    gate.native.attest(good,case)
    return case,bad.read_bytes()
def container(dev,bid):
    return gate.native.checked(P(tool('xcrun','simctl','get_app_container',dev,bid,'data',stage='locate-'+bid)),dev)
def postflight(dev,case,bad_bytes):
    owner=container(dev,SHELF); root=container(dev,AUT)
    require(owner!=root,'not-independent-source')
    good=gate.native.safe(owner,owner/'Documents/Downloads'/case[1])
    bad=gate.native.safe(owner,owner/'Documents/Downloads/Feather-QA-Broken.ipa')
    gate.native.attest(good,case)
    require(bad.stat().st_mode & 0o777 == 0o444 and bad.stat().st_size==len(bad_bytes) and bad.read_bytes()==bad_bytes,'negative-source-changed')
    fact=gate.native.stored_record(root,case)
    db=gate.native.safe(root,root/'Library/Application Support/Feather.sqlite')
    with contextlib.closing(sqlite3.connect(db.as_uri()+'?mode=ro',uri=True)) as cn:
        require(cn.execute('select count(*) from ZIMPORTED').fetchone()[0]==1,'unexpected-library-rows')
    return fact
def phases(dev):
    try:
        runner=container(dev,RUNNER)
        f=gate.native.safe(runner,runner/'Documents/local-picker-phase.txt')
        if f.is_file() and not f.is_symlink() and 0<f.stat().st_size<60:
            text=f.read_text()
            if text in {'entered','batchPicker','singlePicker','selected','confirmed','batchResult','reopened','notFresh','importMenuUnavailable','localImportActionUnavailable','systemPickerNotPresented','providerRootUnavailable','externalContainerMissing','externalDownloadsMissing','externalSourceMissingOrDisabled','negativeFixtureMissing','confirmationUnavailable','noCallbackFeedback','preflightOrImportDidNotFinish','missingPartialResultOrReason','secondPresentationOrReuseFailed','rowNotPersistentOrDuplicate','unclassified'}:return text
    except (Failure,gate.native.Stop,OSError,ValueError): pass
    return None
def run(derived,out):
    require(out.parent.exists() and not out.exists(),'fresh-result-required')
    sha=tool('git','rev-parse','HEAD')
    require(os.environ.get('GITHUB_SHA')==sha and re.fullmatch(r'[0-9a-f]{40}',sha),'wrong-source')
    report=dict(source=sha,physicalDevice=False,provider='independent Files-exposed second app; local Downloads directory, not iCloud',result='failed',method=METHOD)
    def save():
        # Preserve bounded, redacted evidence even if an outer CI step stops.
        fd,name=tempfile.mkstemp(dir=out.parent,prefix=out.name+'.')
        with os.fdopen(fd,'w') as f: json.dump(report,f,sort_keys=True,indent=2); f.write('\n')
        os.replace(name,out)
    save()
    dev=None; xctest_began=False
    try:
        with tempfile.TemporaryDirectory() as work:
            tmp=P(work);other=build_shelf(tmp)
            specs=list((derived/'Build/Products').glob('*.xctestrun'));require(len(specs)==1,'missing-xctestrun')
            app=derived/'Build/Products/Release-iphonesimulator/Feather.app'
            require(plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']==AUT,'wrong-app')
            dev=tool('xcrun','simctl','create','Feather-P13-'+str(uuid.uuid4()),'com.apple.CoreSimulator.SimDeviceType.iPhone-17','com.apple.CoreSimulator.SimRuntime.iOS-26-2',limit=180,stage='create-simulator')
            require(re.fullmatch('[A-Fa-f0-9-]{36}',dev),'invalid-simulator')
            tool('xcrun','simctl','boot',dev,limit=150,stage='boot')
            tool('xcrun','simctl','bootstatus',dev,'-b',limit=540,stage='bootstatus')
            facts=dict(operations=[],registry=[],installAttempts=0,outcome='unverified')
            report['externalFixture']=facts
            host=shelf.Host(dev,other,SHELF,facts,save=save)
            shelf.admit(host,facts)
            owner=container(dev,SHELF)
            # The bundle identity was independently checked. Now prove that
            # launch completed in the data container iOS actually assigned it.
            marker=gate.native.safe(owner,owner/'Library/Caches/P13-launch-id')
            require(not marker.exists(),'unexpected-preexisting-shelf-marker')
            nonce=str(uuid.uuid4())
            launched=tool('xcrun','simctl','launch',dev,SHELF,'--p13-ready',nonce,limit=60,stage='launch-shelf')
            require(re.fullmatch(re.escape(SHELF)+r': [1-9][0-9]*',launched) is not None,'shelf-launch-no-pid')
            end=time.monotonic()+25
            while not marker.exists() and time.monotonic()<end:
                time.sleep(.25)
            require(marker.is_file() and not marker.is_symlink() and marker.stat().st_size==36
                    and marker.read_bytes()==nonce.encode('ascii'),'shelf-not-ready-after-launch')
            facts['launchedWithFreshMarker']=True;save()
            tool('xcrun','simctl','install',dev,app,limit=240,stage='install-release')
            case,bad=seed_external(owner)
            result=tmp/'picker.xcresult'
            xctest_began=True;report['uiCommandStarted']=True;save()
            tool('xcodebuild','test-without-building','-xctestrun',specs[0],'-destination','platform=iOS Simulator,id='+dev,
                 '-only-testing:FeatherSmoke/FeatherSmoke/'+METHOD,'-parallel-testing-enabled','NO','-test-timeouts-enabled','YES',
                 '-maximum-test-execution-time-allowance','450','-resultBundlePath',result,limit=900,stage='external-picker-xctest')
            data=json.loads(tool('xcrun','xcresulttool','get','test-results','summary','--path',result,stage='read-xc-summary'))
            require(data.get('passedTests')==1 and data.get('failedTests')==0 and data.get('skippedTests')==0,'wrong-test-count')
            tests=json.loads(tool('xcrun','xcresulttool','get','test-results','tests','--path',result,stage='read-xc-tests'))
            def walk(nodes):
                for n in nodes:
                    if n.get('nodeType')=='Test Case':yield n
                    else:yield from walk(n.get('children',[]))
            rows=list(walk(tests['testNodes']))
            require(len(rows)==1 and METHOD+'()' in str(rows[0].get('nodeIdentifier',rows[0].get('name'))) and str(rows[0].get('result')).lower()=='passed','wrong-test-method')
            report.update(file=postflight(dev,case,bad),result='passed')
    except (Failure,gate.native.Stop,shelf.AdmissionError,OSError,KeyError,ValueError,sqlite3.Error,plistlib.InvalidFileException) as e:
        report['stage']=str(e) if isinstance(e,(Failure,gate.native.Stop,shelf.AdmissionError)) else type(e).__name__
    finally:
        if dev and re.fullmatch('[A-Fa-f0-9-]{36}',dev):
            report['uiCommandStarted']=xctest_began
            report['lastUITestPhase']=phases(dev) if xctest_began else None
            try: tool('xcrun','simctl','shutdown',dev,limit=70,stage='cleanup')
            except Failure:pass
            try:tool('xcrun','simctl','delete',dev,limit=90,stage='delete')
            except Failure:report.update(result='failed',cleanup='failed')
        save()
    print(json.dumps(report,sort_keys=True));require(report['result']=='passed','external-picker-not-verified')
if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--derived',required=True,type=P);parser.add_argument('--result',required=True,type=P)
    a=parser.parse_args();run(a.derived,a.result)
