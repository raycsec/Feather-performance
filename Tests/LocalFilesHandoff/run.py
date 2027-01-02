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
native_host=module('p13_native_host',ROOT/'Tests/LocalFilesHandoff/native_runner.py')

exact=module('p14_exact_boot',ROOT/'Tests/LocalFilesHandoff/P14/exact_evidence.py')

targeted=module('p13_targeted_provider',ROOT/'Tests/LocalFilesHandoff/targeted_provider.py')

class ScopedHost(shelf.Host):
    def __init__(self,*args,simctl,**kwargs):
        super().__init__(*args,**kwargs);self.simctl=simctl
    def sim(self,stage,action,*args,limit):
        return self.command(stage,[self.simctl,action,self.dev,*map(str,args)],limit)
    def attest_bundle(self):
        raw=self.sim('locate-specific-shelf','get_app_container',self.bid,'app',limit=45)
        if not shelf.matches_bundle(self.dev,P(raw.decode().strip()),self.expected,self.bid):
            raise shelf.AdmissionError('installed-shelf-identity-mismatch')

def build_shelf(tmp, arch, shelf_id=SHELF):
    require(arch in ('arm64','x86_64'),'invalid-fixture-architecture')
    app=tmp/'FixtureShelf.app'; app.mkdir()
    (app/'Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleExecutable='FixtureShelf', CFBundleIdentifier=shelf_id, CFBundleName='Feather Test Source',
        CFBundleDisplayName='Feather Test Source', CFBundleVersion='1', CFBundleShortVersionString='1.0',
        CFBundlePackageType='APPL', CFBundleInfoDictionaryVersion='6.0', UIDeviceFamily=[1,2],
        MinimumOSVersion='16.0', CFBundleSupportedPlatforms=['iPhoneSimulator'], LSRequiresIPhoneOS=True,
        UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True, UILaunchScreen={},
        UIApplicationSceneManifest=dict(UIApplicationSupportsMultipleScenes=False,
            UISceneConfigurations={"UIWindowSceneSessionRoleApplication":[dict(
                UISceneConfigurationName="Fixture Shelf",UISceneClassName="UIWindowScene",UISceneDelegateClassName="ShelfScene")]}))))
    # Ship synthetic payloads as inert test resources. Only the independent
    # fixture app writes its own Documents; the host never seeds a provider cache.
    good=app/'P14Good.bin'
    gate.seed.fixture(good,['CI Local Fixture'])
    gate.native.attest(good,source_case())
    (app/'P14Bad.bin').write_bytes(BAD_BYTES)
    tool('xcrun','--sdk','iphonesimulator','clang','-target',arch+'-apple-ios16.0-simulator','-fobjc-arc',
         '-framework','UIKit','-framework','Foundation',ROOT/'Tests/LocalFilesHandoff/FixtureShelf.m',ROOT/'Tests/LocalFilesHandoff/OrdinaryExport.m','-o',app/'FixtureShelf',
         stage='build-external-simulator-app')
    tool('xcrun','lipo',app/'FixtureShelf','-verify_arch',arch,stage='verify-architecture-of-simulator-fixture')
    tool('codesign','--force','--sign','-','--timestamp=none',app,stage='seal-simulator-fixture')
    tool('codesign','--verify','--strict',app,stage='verify-simulator-fixture')
    return app

BAD_BYTES=b'synthetic negative control, not a ZIP\n'
def source_case():
    return ('external','Feather-QA-Local-Tide.ipa',*gate.SMALL[2:5])
def attest_published(root):
    """Read only files published by the synthetic source's active scene."""
    case=source_case()
    dest=gate.native.safe(root,root/'Documents/Downloads')
    good=gate.native.safe(root,dest/case[1]);bad=gate.native.safe(root,dest/'Feather-QA-Broken.ipa')
    gate.native.attest(good,case)
    gate.native.attest(bad,('bad',bad.name,'',len(BAD_BYTES),hashlib.sha256(BAD_BYTES).hexdigest()))
    marker=gate.native.safe(root,root/'Documents/Feather QA Source/Origin.txt')
    gate.native.attest(marker,('marker',marker.name,'',len(MARKER),hashlib.sha256(MARKER).hexdigest()))
    return case,BAD_BYTES
MARKER=b'Feather QA independent provider\n'
def container(dev,bid):
    return gate.native.checked(P(tool('xcrun','simctl','get_app_container',dev,bid,'data',stage='locate-'+bid)),dev)
def postflight(dev,case,bad_bytes,shelf_id=SHELF):
    owner=container(dev,shelf_id); root=container(dev,AUT)
    require(owner!=root,'not-independent-source')
    verified,bad_content=attest_published(owner)
    require(verified==case and bad_content==bad_bytes,'source-publication-mismatch')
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
            if text in {'coldOneConfirmed','coldSingleResultMissing','systemPickerGone','pickerStillPresentedAfterOpen','entered','batchPicker','singlePicker','selected','confirmed','batchResult','reopened','notFresh','importMenuUnavailable','localImportActionUnavailable','systemPickerNotPresented','providerRootUnavailable','externalContainerMissing','externalDownloadsMissing','externalSourceMissingOrDisabled','negativeFixtureMissing','confirmationUnavailable','noCallbackFeedback','preflightOrImportDidNotFinish','missingPartialResultOrReason','secondPresentationOrReuseFailed','rowNotPersistentOrDuplicate','unclassified','localProviderNotVerified','ordinaryFolderNotFound','ordinaryFilesUnavailable'}:return text
    except (Failure,gate.native.Stop,OSError,ValueError): pass
    return None
CONTROL='testP14StandaloneFilesProviderObservation'
NAV_FAILURES=frozenset(('externalDownloadsMissing','externalContainerMissing','externalSourceMissingOrDisabled','providerRootUnavailable'))
ROUTE_STEPS=frozenset(('entry','shelf','shelfDidNotOpen','downloads','filesNotVisible','filesVisible','controlVisible','controlNotVisible'))
def route_receipt(dev,mode):
    """Host-side allowlist. Never return arbitrary labels, paths or failure strings."""
    require(mode in ('product','standalone'),'invalid-observation-mode')
    try:
        runner=container(dev,RUNNER)
        f=gate.native.safe(runner,runner/('Documents/local-picker-'+mode+'-route.txt'))
        if not f.is_file() or not 0<f.stat().st_size<=2048: return []
        rows=[]
        for line in f.read_text(encoding='ascii').splitlines():
            m=re.fullmatch(r'([A-Za-z]+):([01]{5})',line)
            if not m or m[1] not in ROUTE_STEPS or len(rows)>=48: return []
            rows.append(dict(step=m[1],visible=dict(zip(('shelf','uniqueRoot','downloads','good','bad'),[x=='1' for x in m[2]]))))
        return rows
    except (Failure,gate.native.Stop,OSError,ValueError):return []
def case_rows(tests):
    def walk(nodes):
        for n in nodes:
            if n.get('nodeType')=='Test Case':yield n
            else:yield from walk(n.get('children',[]))
    return list(walk(tests['testNodes']))
def observe_after_failure(dev,spec,tmp,boot):
    out={'status':'not-demonstrated','productPass':False,'importAttempted':False}
    result=tmp/'standalone.xcresult'
    try:
        tool('xcodebuild','test-without-building','-xctestrun',spec,'-destination','platform=iOS Simulator,id='+dev,
             '-only-testing:FeatherSmoke/FeatherSmoke/'+CONTROL,'-parallel-testing-enabled','NO','-test-timeouts-enabled','YES',
             '-maximum-test-execution-time-allowance','180','-resultBundlePath',result,limit=225,stage='standalone-provider')
        summary=json.loads(tool('xcrun','xcresulttool','get','test-results','summary','--path',result,stage='control-summary'))
        dest=exact.attest_summary(summary,boot)
        cases=case_rows(json.loads(tool('xcrun','xcresulttool','get','test-results','tests','--path',result,stage='control-tests')))
        ident=cases[0].get('nodeIdentifier',cases[0].get('name','')) if len(cases)==1 else ''
        require(ident.split('/')[-1]==CONTROL+'()' and str(cases[0].get('result')).lower()=='passed','wrong-control-method')
        out.update(status='standalone-files-visible',destination=dest)
    except (Failure,exact.EvidenceError,ValueError,OSError,KeyError,TypeError,IndexError):
        pass # Scope is strictly diagnostic. It never masks the original failure.
    out['route']=route_receipt(dev,'standalone')
    return out
def run(derived,out,native_arm=False,exact273=False):
    require(out.parent.exists() and not out.exists(),'fresh-result-required')
    sha=tool('git','rev-parse','HEAD')
    circle=exact.is_circle(os.environ)
    expected=exact.context(os.environ)['source'] if circle else os.environ.get('GITHUB_SHA')
    require(expected==sha and re.fullmatch(r'[0-9a-f]{40}',sha),'wrong-source')
    if circle: require(native_arm and exact273,'circle-exact-native-only')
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
            tmp=P(work)
            if native_arm:
                if exact273:
                    require(os.environ.get('P14_EXACT_RUNTIME')=='1','missing-exact-runtime-admission')
                    admission=json.loads((exact.work_temp(os.environ)/'P14-runtime.json').read_text())
                    registration=exact.registered(admission,exact.context(os.environ))
                    report['environment']={k:admission[k] for k in (*exact.context(os.environ),'architecture','xcode','simulatorSDK','observedRuntime')}
                    report['buildVolumeSampling']={}
                else: report['environment']=native_host.verify_environment(tool)
                save()
            shelf_id=targeted.new_identity() if native_arm else SHELF
            simname='Feather-P13-'+str(uuid.uuid4())
            if native_arm:
                before=time.monotonic()
                simctl=targeted.owned_simctl(tool('xcrun','--find','simctl',limit=30,stage='resolve-simctl'),
                                           os.environ['DEVELOPER_DIR'])
                require(simctl is not None,'unexpected-simctl-location')
                report['resolveToolSeconds']=round(time.monotonic()-before,2);save()
            other=build_shelf(tmp,'arm64' if native_arm else 'x86_64',shelf_id)
            dev=tool('xcrun','simctl','create',simname,'com.apple.CoreSimulator.SimDeviceType.iPhone-17',(registration['identifier'] if exact273 else native_host.RUNTIME),limit=180,stage='create-simulator')
            require(re.fullmatch('[A-Fa-f0-9-]{36}',dev),'invalid-simulator')
            tool('xcrun','simctl','boot',dev,limit=150,stage='boot')
            tool('xcrun','simctl','bootstatus',dev,'-b',limit=540,stage='bootstatus')
            facts=dict(operations=[],registry=[],installAttempts=0,outcome='unverified')
            report['externalFixture']=facts
            def observe_boot(phase):
                if exact273:
                    report['stage']=phase+'-targeted-boot-attestation';save()
                    boot=exact.attest_boot(simctl,dev,simname,registration)
                    report[phase+'Target']=boot;save()
                    return True
                ds=json.loads(tool(simctl,'list','devices','--json',limit=45,stage='verify-owned-boot-state'))['devices']
                require(targeted.owned_booted(ds,native_host.RUNTIME,dev,simname),'wrong-owned-boot-state')
                return True
            def scoped():
                return ScopedHost(dev,other,shelf_id,facts,save=save,simctl=simctl)
            if native_arm:
                facts['ownedBooted']=observe_boot('first');save()
                targeted.admit_once(scoped(),facts,shelf.CommandError,shelf.AdmissionError)
            else:
                shelf.admit(shelf.Host(dev,other,shelf_id,facts,save=save),facts)
            owner=container(dev,shelf_id)
            def fresh_launch(previous):
                require(container(dev,shelf_id)==owner,'changed-fixture-container')
                marker=gate.native.safe(owner,owner/'Library/Caches/P13-launch-id')
                diag=gate.native.safe(owner,owner/'Library/P14-shelf-startup')
                k='firstLaunch' if previous is None else 'secondLaunch'
                def emit(snapshot):
                    facts[k]=snapshot;save()
                return native_host.write_launch_marker(tool,dev,shelf_id,marker,previous,
                                                       str(uuid.uuid4()),25,time.sleep,time.monotonic,
                                                       diagnostic=diag,emit=emit)
            first=fresh_launch(None)
            case,bad=attest_published(owner)
            facts.update(launchedWithFreshMarker=True,sourceSealedBeforeBuild=True);save()
            if native_arm:
                def park():
                    tool('xcrun','simctl','shutdown',dev,limit=60,stage='park-owned-simulator')
                    facts['parkedForBuild']=True;save()
                def build():
                    report['buildStatus']='running-after-fixture-admission';save()
                    if exact273:
                        def sample():
                            try: exact.update_sample(report['buildVolumeSampling'],exact.volume_free(),12*2**30)
                            finally: save()
                        seconds=native_host.compile_release(ROOT,derived,sample=sample)
                    else: seconds=native_host.compile_release(ROOT,derived)
                    report['buildStatus']='passed';report['buildSeconds']=seconds;save()
                    return seconds
                def resume():
                    tool('xcrun','simctl','boot',dev,limit=150,stage='resume-owned-simulator')
                    tool('xcrun','simctl','bootstatus',dev,'-b',limit=540,stage='resume-owned-bootstatus')
                def attest():
                    # New deadline after the long build, same identity and no install path.
                    facts['sameDeviceRebooted']=observe_boot('resumed');save()
                    targeted.attest_target(scoped(),shelf.CommandError)
                    require(attest_published(container(dev,shelf_id))==(case,bad),'parked-source-changed')
                native_host.with_parked_device(park,build,resume,attest,lambda:fresh_launch(first))
                facts['secondLaunchConfirmedAfterBuild']=True;save()
            specs=list((derived/'Build/Products').glob('*.xctestrun'));require(len(specs)==1,'missing-xctestrun')
            app=derived/'Build/Products/Release-iphonesimulator/Feather.app'
            require(plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']==AUT,'wrong-app')
            tool('xcrun','simctl','install',dev,app,limit=240,stage='install-release')
            require(attest_published(container(dev,shelf_id))==(case,bad),'rebooted-source-mismatch')
            facts['sourceSealedBeforeColdPicker']=True;save()
            result=tmp/'picker.xcresult'
            xctest_began=True;report['uiCommandStarted']=True;save()
            try:
                tool('xcodebuild','test-without-building','-xctestrun',specs[0],'-destination','platform=iOS Simulator,id='+dev,
                     '-only-testing:FeatherSmoke/FeatherSmoke/'+METHOD,'-parallel-testing-enabled','NO','-test-timeouts-enabled','YES',
                     '-maximum-test-execution-time-allowance','450','-resultBundlePath',result,limit=900,stage='external-picker-xctest')
            except Failure:
                phase=phases(dev);report['lastUITestPhase']=phase
                report['productRoute']=route_receipt(dev,'product');save()
                if exact273 and phase in NAV_FAILURES:
                    report['standaloneAfterProductFailure']=observe_after_failure(dev,specs[0],tmp,report['resumedTarget'])
                    save()
                raise
            data=json.loads(tool('xcrun','xcresulttool','get','test-results','summary','--path',result,stage='read-xc-summary'))
            require(data.get('passedTests')==1 and data.get('failedTests')==0 and data.get('skippedTests')==0,'wrong-test-count')
            if exact273:
                require(report['firstTarget']==report['resumedTarget'],'boot-receipts-disagree')
                report['xcresultDestination']=exact.attest_summary(data,report['resumedTarget']);save()
            tests=json.loads(tool('xcrun','xcresulttool','get','test-results','tests','--path',result,stage='read-xc-tests'))
            def walk(nodes):
                for n in nodes:
                    if n.get('nodeType')=='Test Case':yield n
                    else:yield from walk(n.get('children',[]))
            rows=list(walk(tests['testNodes']))
            require(len(rows)==1 and METHOD+'()' in str(rows[0].get('nodeIdentifier',rows[0].get('name'))) and str(rows[0].get('result')).lower()=='passed','wrong-test-method')
            report.update(file=postflight(dev,case,bad,shelf_id),stage='complete',result='passed')
    except (Failure,gate.native.Stop,shelf.AdmissionError,OSError,KeyError,ValueError,sqlite3.Error,plistlib.InvalidFileException) as e:
        report['stage']=str(e) if isinstance(e,(Failure,gate.native.Stop,shelf.AdmissionError,native_host.EnvironmentMismatch,exact.EvidenceError)) else type(e).__name__
    finally:
        if dev and re.fullmatch('[A-Fa-f0-9-]{36}',dev):
            report['uiCommandStarted']=xctest_began
            if 'lastUITestPhase' not in report: report['lastUITestPhase']=phases(dev) if xctest_began else None
            try: tool('xcrun','simctl','shutdown',dev,limit=70,stage='cleanup')
            except Failure:pass
            try:tool('xcrun','simctl','delete',dev,limit=90,stage='delete')
            except Failure:report.update(result='failed',cleanup='failed')
        save()
    print(json.dumps(report,sort_keys=True));require(report['result']=='passed','external-picker-not-verified')
if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--derived',required=True,type=P);parser.add_argument('--result',required=True,type=P)
    parser.add_argument('--native-arm-build',action='store_true')
    parser.add_argument('--exact-273',action='store_true')
    a=parser.parse_args();require(not a.exact_273 or a.native_arm_build,'exact-native-only');run(a.derived,a.result,a.native_arm_build,a.exact_273)
