"""Independent official iOS Simulator Keychain check. No live device, profile import, account login or arbitrary file access."""
import argparse,datetime,hashlib,json,os,pathlib,plistlib,platform,re,secrets,shutil,subprocess,sys,tempfile,time,uuid
from project import configure,require,ROOT,git
P=pathlib.Path
CASES={"first":{"missingDistinctFromEmpty","explicitEmptyRead","nonEmptyRead","conflictingInsertPreserved","mintedReference","storedModernAndBERWithExactSources","verifiedRecoveryAddOnly","equalAndUnequalExistingBothRefused"},
       "second":{"productionKeychainAcrossRelaunch","selectedLeafAndProfileMember","nonmemberCannotConfirm","deletedPersistentRefIsNotFound","reopenedModernAndBERFromPrivateStore","untouchedExactSourcesVerified","noImportOnDamagedMACOrWrongCredential","exactAccountRemovalPreservedNeighbour","exactCleanup","explicitEmptyIdentityEligible","missingCannotClaimEmptyIdentity","offlineAdvisoryDidNotBlock"}}
UNAVAILABLE={-34018,-25308,-25291,-25293}
class StageFailure(Exception):
    def __init__(self,stage,status="failed",osstatus=None):
        self.stage,self.status,self.osstatus=stage,status,osstatus
def command(*args,limit=90):
    r=subprocess.run([str(v) for v in args],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.PIPE,
                     env={**os.environ,'LC_ALL':'C'},timeout=limit, text=True)
    if r.returncode and args[0]=='xcodebuild':
        # No credentials exist in this compiler input. Show only bounded source/compiler diagnostics.
        for line in [q for q in (r.stdout+'\n'+r.stderr).splitlines() if 'error:' in q][:10]:
            print('P8 probe compiler:',re.sub(r'/[^\s:]+/', '',line)[:320],flush=True)
    if r.returncode: raise StageFailure('tool-'+P(str(args[0])).name+':'+str(r.returncode))
    return r.stdout.strip()
def generate(work,fixtures,*,modern=False):
    # Never point this at the checkout, an identity source, or an existing user's files.
    work.mkdir(mode=0o700);fixtures.mkdir(mode=0o700)
    passfile=fixtures/'password';passfile.write_text(secrets.token_hex(16))
    enc='file:'+str(passfile)
    command('openssl','version')
    for tag in ('selected','foreign'):
        key,leaf=work/(tag+'.key'),work/(tag+'.pem')
        command('openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','2','-subj','/CN=Feather local metadata fixture '+tag,'-keyout',key,'-out',leaf)
        command('openssl','x509','-in',leaf,'-outform','DER','-out',work/(tag+'.der'))
    command('openssl','pkcs12','-export','-inkey',work/'selected.key','-in',work/'selected.pem','-passout',enc,'-out',fixtures/'selected.p12')
    command('openssl','pkcs12','-export','-inkey',work/'selected.key','-in',work/'selected.pem','-passout','pass:','-out',fixtures/'empty.p12')
    if modern:
        require(not (fixtures/'modern-pbmac1.p12').exists(),'new private test directory required')
        # Same ephemeral fixture identity and same explicitly stored password;
        # only the public encoding/strong protection differs.
        command('openssl','pkcs12','-export','-inkey',work/'selected.key','-in',work/'selected.pem',
                '-keypbe','AES-256-CBC','-certpbe','AES-256-CBC','-iter','100000','-macalg','SHA256',
                '-pbmac1_pbkdf2','-pbmac1_pbkdf2_md','SHA256','-passout',enc,'-out',fixtures/'modern-pbmac1.p12')
        raw=(fixtures/'modern-pbmac1.p12').read_bytes()
        def field(b):
            require(len(b)>=2,'invalid generated field');n=b[1];k=2
            if n>=128:
                count=n-128;require(0<count<=4 and len(b)>=k+count,'invalid generated length')
                n=int.from_bytes(b[k:k+count],'big');k+=count
            require(k+n<=len(b),'invalid generated size')
            return b[0],b[k:k+n],b[k+n:]
        tg,allFields,tail=field(raw);require(tg==48 and not tail,'unexpected generated PFX')
        (fixtures/'modern-ber.p12').write_bytes(b'\x30\x80'+allFields+b'\0\0')
        # A negative only: corrupt one byte of the generated public integrity
        # tag, never the original and never a user's identity.
        _,_,rem=field(allFields);_,_,rem=field(rem);tag,mac,end=field(rem)
        require(tag==48 and not end,'missing generated MAC')
        _,dig,_=field(mac);_,_,val=field(dig);tag,tagBytes,last=field(val)
        require(tag==4 and len(tagBytes)==32 and not last and raw.count(tagBytes)==1,'unexpected generated integrity tag')
        damaged=bytearray(raw);damaged[raw.index(tagBytes)]^=1
        (fixtures/'damaged.p12').write_bytes(damaged)
    (fixtures/'public-leaf-sha256').write_text(hashlib.sha256((work/'selected.der').read_bytes()).hexdigest().upper())
    now=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    for name,cert in (('member','selected'),('other','foreign')):
        body={'Name':'not an Apple authorization','AppIDName':'Test only','TeamName':'Local tests','TimeToLive':1,'UUID':'B0EA3AC4-CC91-4F36-9B49-37F38469C35C','Version':1,'ApplicationIdentifierPrefix':['PROBE00001'],'TeamIdentifier':['PROBE00001'],
              'Entitlements':{'application-identifier':'PROBE00001.org.example.keychainprobe','com.apple.developer.team-identifier':'PROBE00001','get-task-allow':False},
              'CreationDate':now-datetime.timedelta(hours=1),'ExpirationDate':now+datetime.timedelta(hours=12),
              'Platform':['iOS'],'DeveloperCertificates':[(work/(cert+'.der')).read_bytes()]}
        # Synthetic equivalent of common Apple top-level field types only.
        body.update({'IsXcodeManaged':False,'PPQCheck':False,'ProvisionedDevices':['fixture-device'],
                     'DER-Encoded-Profile':b'inert fixture not an Apple credential'})
        body['Entitlements']['keychain-access-groups']=['PROBE00001.org.example.keychainprobe']
        local=work/(name+'.plist');local.write_bytes(plistlib.dumps(body))
        command('openssl','cms','-sign','-binary','-nodetach','-in',local,'-signer',work/'foreign.pem','-inkey',work/'foreign.key','-outform','DER','-out',fixtures/(name+'.cms'))
def validate(data,phase,pid):
    require(isinstance(data,dict),'malformed phase')
    result=data.get('result')
    if result!='passed':
        stage=data.get('stage')
        require(isinstance(stage,str) and re.fullmatch(r'[a-z0-9-]{1,72}',stage),'unsafe failure category')
        code=data.get('osStatus');require(code is None or type(code) is int,'bad OS status')
        if result=='system-unavailable' and code in UNAVAILABLE:raise StageFailure(stage,result,code)
        raise StageFailure(stage)
    require(data.get('stage')==phase and type(data.get('pid')) is int and data['pid']==pid and
            set(data)==CASES[phase]|{'result','stage','pid','simulatorProtectedDataAvailable'} and
            all(data[k] is True for k in CASES[phase]) and type(data['simulatorProtectedDataAvailable']) is bool,'incomplete observation')
    if not data['simulatorProtectedDataAvailable']:raise StageFailure('system-protected-data-not-reported-available','system-unavailable')
    return {k:data[k] for k in sorted(CASES[phase]|{'simulatorProtectedDataAvailable'})}
def await_report(p,phase,pid):
    deadline=time.monotonic()+55
    while time.monotonic()<deadline:
        if p.is_file():
            require(not p.is_symlink() and p.stat().st_size<4096,'invalid report')
            return validate(json.loads(p.read_text()),phase,pid)
        time.sleep(.25)
    raise StageFailure(phase+'-receipt-timeout')
def install_probe(device,app):
    # Fresh, exact simulator only. A timeout is never a pass and never a reason to
    # start another install/launch. Preserve the cutoff, not the full private environment.
    started=time.monotonic()
    try:command('xcrun','simctl','install',device,app,limit=180)
    except subprocess.TimeoutExpired as error:
        raise StageFailure('test-app-install-timeout') from error
    return int(time.monotonic()-started)

def parse_pid(s):
    m=re.search(r':\s*([1-9][0-9]*)\s*$',s);require(m,'no launched process evidence');return int(m.group(1))
def main():
    a=argparse.ArgumentParser();a.add_argument('--spm',required=True,type=P);a.add_argument('--result',required=True,type=P);args=a.parse_args()
    os.umask(0o077);report=args.result.resolve();sha=git(ROOT,'rev-parse','HEAD').decode().strip()
    require(not report.exists() and not report.is_relative_to(ROOT) and report.parent.is_dir(),'fresh external report required')
    require(not git(ROOT,'status','--porcelain','--untracked-files=no','--ignore-submodules=dirty') and
            os.getenv('GITHUB_SHA',sha)==sha,'committed checkout required')
    if os.getenv('GITHUB_ACTIONS'):
        require(os.environ.get('GITHUB_REPOSITORY','').lower()=='raycsec/feather-performance' and
                args.spm.resolve()==(P(os.environ['RUNNER_TEMP'])/'feather-p8-probe-spm').resolve(),'unexpected CI origin or dependency location')
    r={'source':sha,'fixture':'fresh-app-on-new-simulator','usesOwnerIdentity':False,'physicalDevice':False,
       'actualPhoneLockOrUnlockTested':False,'developerAuthorizationVerified':False,'defaultKeychainChanged':False,
       'systemInstallTested':False,'pkcs12Coverage':'production import/store/reopen with the resolved iOS simulator binary slice; no codesigning or installation', 'phases':{}}
    device=None;stage='host';code=1
    try:
        if sys.platform!='darwin':raise StageFailure('apple-simulator-required','system-unavailable')
        if args.spm.resolve().name=='feather-p8-probe-spm':
            sys.path.insert(0,str(ROOT/'Tests/SimulatorProbeInputs'))
            from prepare import verify_consumer,Fail
            try:verify_consumer(args.spm.resolve())
            except Fail as error:raise StageFailure('pinned-input-'+str(error)) from None
        sdk=command('xcrun','--sdk','iphonesimulator','--show-sdk-version')
        require(sdk=='26.2','expected the CI simulator SDK')
        r['simulatorSDK']=sdk;bid='com.raysec.tests.keychain-'+str(uuid.uuid4())
        with tempfile.TemporaryDirectory(prefix='Feather-KC-') as temp:
            w=P(temp);stage='build-project'
            project=configure(w,args.spm.resolve(),bid,sha)
            command('xcodebuild','-quiet','-project',project,'-target','IdentityProbe','-configuration','Release',
                    '-sdk','iphonesimulator','ONLY_ACTIVE_ARCH=YES','ARCHS='+platform.machine(),'CODE_SIGN_STYLE=Manual',
                    'CODE_SIGN_IDENTITY=-','DEVELOPMENT_TEAM=','CONFIGURATION_BUILD_DIR='+str(w/'products'),
                    'OBJROOT='+str(w/'obj'),'SYMROOT='+str(w/'sym'),'SHARED_PRECOMPS_DIR='+str(w/'pch'),limit=220)
            app=w/'products/IdentityProbe.app'
            require(plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']==bid,'wrong disposable app')
            command('xcrun','lipo',app/'IdentityProbe','-verify_arch',platform.machine())
            stage='generate-tests';generate(w/'host-only',w/'synthetic',modern=True)
            stage='create-new-simulator'
            raw=command('xcrun','simctl','create','Feather-KC-'+str(uuid.uuid4()),'com.apple.CoreSimulator.SimDeviceType.iPhone-17','com.apple.CoreSimulator.SimRuntime.iOS-26-2')
            device=str(uuid.UUID(raw));stage='boot'
            command('xcrun','simctl','boot',device,limit=150);command('xcrun','simctl','bootstatus',device,'-b',limit=480)
            stage='install-test-only';r['testInstallLimitSeconds']=180
            r['testInstallElapsedSeconds']=install_probe(device,app)
            container=P(command('xcrun','simctl','get_app_container',device,bid,'data')).resolve()
            parts=[s.lower() for s in container.parts]
            require(device.lower() in parts and container.is_dir() and 'application' in parts,'unexpected disposable container')
            docs=container/'Documents';require(docs.is_dir() and not docs.is_symlink(),'missing new container')
            shutil.copytree(w/'synthetic',docs/'private-synthetic-input')
            previous=None
            for phase in ('first','second'):
                stage=phase+'-launch';pid=parse_pid(command('xcrun','simctl','launch',device,bid,'--'+phase))
                if previous is not None:require(previous!=pid,'must be a different process')
                stage=phase+'-verify';r['phases'][phase]=await_report(docs/(phase+'.json'),phase,pid)
                previous=pid;command('xcrun','simctl','terminate',device,bid)
            r['distinctProcessIDs']=True;code=0;r['result']='passed'
    except StageFailure as e:
        code=77 if e.status=='system-unavailable' else 1;r.update(result=e.status,stage=stage,reason=e.stage)
        if e.osstatus is not None:r['observedOSStatus']=e.osstatus
    except (OSError,ValueError,subprocess.SubprocessError) as e:
        r.update(result='failed',stage=stage,reason=type(e).__name__)
    finally:
        if device:
            try:
                try:subprocess.run(['xcrun','simctl','shutdown',device],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=70)
                except (OSError,subprocess.SubprocessError):pass
                command('xcrun','simctl','delete',device,limit=65);r['fixtureContentsRemovedWithDevice']=True
            except (OSError,StageFailure,subprocess.SubprocessError) as e:r.update(result='failed',stage='remove-disposable-device',reason=type(e).__name__);code=1
        with report.open('x') as f:json.dump(r,f,sort_keys=True,indent=2);f.write('\n')
    print('P8 simulated Keychain:',r['result'],r.get('stage','two processes'),flush=True)
    return code
if __name__=='__main__':sys.exit(main())
