"""Two independent public-asset tests through the real Release app on a new simulator.
Same derived product as the P2 release UI build. No private input/credential and no signing."""
import argparse,contextlib,contextvars,hashlib,importlib.util,json,os,pathlib,plistlib,platform,re,sqlite3,subprocess,sys,tempfile,time,uuid
from public_witness import ASSETS
P=pathlib.Path;ROOT=P(__file__).resolve().parents[2];BID='com.raysec.IMUNavigator'
TREE='6dae5ef30ec7d2bc007a3d2ad5dbc1f0cd09f405f00664ef5c04e67a62459938'
METHODS={'store':'testP9ManualStoreAsset','ordinary':'testP9ManualOrdinaryAsset'}
RUNNER_BID='org.example.feather.ci.Smoke.xctrunner'
STEPS=frozenset('entered library menu prompt typed rejectedPage submitted row reopened'.split())
class StageError(Exception):pass
def observed_test_step(file):
 # Only the final bounded enumerated runner marker. Never preserve text entered
 # into an app or XCTest logs. A marker is a diagnostic, not an assertion.
 try:
  if file.is_symlink() or not file.is_file() or file.stat().st_size>16:return None
  with file.open('rb') as handle: data=handle.read(17)
  text=data.decode('ascii')
  return text if text in STEPS else None
 except (OSError,UnicodeError):return None
CASE_DEADLINE=contextvars.ContextVar('url_case_deadline',default=None)
def need(x,msg):
 if not x:raise StageError(msg)
def call(args,timeout=80,stage='host-tool'):
 deadline=CASE_DEADLINE.get()
 if deadline is not None:
  left=deadline-time.monotonic()
  if left<=0:raise StageError(stage+'-case-deadline')
  timeout=min(timeout,left)
 # A timeout still identifies the exact operation. Preserve only fixed public test labels.
 try:
  p=subprocess.run(list(map(str,args)),capture_output=True,text=True,timeout=timeout)
 except subprocess.TimeoutExpired as e:
  def decoded(value):return value.decode(errors='replace') if isinstance(value,bytes) else (value or '')
  markers=re.findall(r'P9_URL (submit|row|reopened)\b',decoded(e.stdout)+'\n'+decoded(e.stderr))
  raise StageError(stage+'-timeout'+('-last-'+markers[-1] if markers else '')) from None
 if p.returncode:
  markers=re.findall(r'P9_URL_FAILURE ([a-zA-Z]+)',p.stdout+'\n'+p.stderr)
  raise StageError(markers[-1] if markers else stage)
 return p.stdout.strip()
def p2module():
 spec=importlib.util.spec_from_file_location('p2url',ROOT/'Tests/P2UI/gate.py');mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod);return mod
def tree_hash(path):
 h=hashlib.sha256();files=[p for p in path.rglob('*') if p.is_file()]
 need(not any(p.is_symlink() for p in path.rglob('*')),'unexpectedLinkInRestoredTree')
 for f in sorted(files,key=lambda x:x.relative_to(path).as_posix().encode()):
  name=f.relative_to(path).as_posix().encode();length=f.stat().st_size
  with f.open('rb') as src:item=hashlib.file_digest(src,'sha256').digest()
  h.update(len(name).to_bytes(4,'big')+name+length.to_bytes(8,'big')+item)
 return len(files),h.hexdigest()
def observed_job(root):
 # Only the new simulator and an intentionally bounded allowlist of lifecycle facts.
 # Never export titles, identifiers, raw details, original URLs, filesystem paths or CPU data.
 f=root/'Library/Application Support/FeatherOperations/jobs-v1.json'
 if not f.is_file() or f.is_symlink() or not 0<f.stat().st_size<1<<20:return {}
 rows=[r for r in json.loads(f.read_bytes()).get('jobs',[]) if r.get('kind')=='download']
 if len(rows)!=1:return {'downloadJobs':len(rows)}
 r=rows[0]
 stages={'Downloading','Waiting to retry','Reading','Importing directly to library','Extracting','Saving','Completed','Checking','Preparing'}
 reasons={'downloadRejected','transportFailure','invalidArchive','partialTransfer','receivedNotPackage','downloadPartial','downloadResponseNotPackage','sourceChanged','inboxUnavailable','diskFull','none'}
 states={'running','succeeded','handedOff','failed','cancelled','interrupted'}
 value={'downloadJobs':1,'status':r.get('status') if r.get('status') in states else 'other',
        'stage':r.get('stage') if r.get('stage') in stages else 'other','terminalReason':r.get('terminalReason','none') if r.get('terminalReason','none') in reasons else 'other'}
 for k in ['current','total','receivedPackageBytes']:
  if type(r.get(k))==int and 0<=r[k]<=2**63-1:value[k]=r[k]
 return value

def attest_db(support,size,sha,restored,binary):
 record=support/'FeatherOriginalImportIndex-v1/records'/f'{sha}-{size}.json'
 need(record.is_file() and not record.is_symlink() and record.stat().st_size<65536,'noOriginalReceipt')
 j=json.loads(record.read_bytes());need(j.get('schema')==1 and j['original']=={'sha256':sha,'byteCount':size},'wrongSourceBytes')
 rid=str(uuid.UUID(j['versionID']));seal=j['manifestSHA256'];need(re.fullmatch('[a-f0-9]{64}',seal),'invalidSeal')
 need(hashlib.sha256(f'Feather-Original-IPA/v1\n{sha}\n{size}\n{rid}\n{seal}'.encode()).hexdigest()==j['checksum'],'receiptChecksum')
 store=support/'FeatherBundleSnapshots-v1'
 need((store/rid/'seal').read_bytes().hex()==seal,'wrongManifestSeal')
 db=support/'Feather.sqlite';need(db.is_file() and not db.is_symlink(),'missingProductLibrary')
 with contextlib.closing(sqlite3.connect(db.as_uri()+'?mode=ro',uri=True,timeout=3)) as cn:
  cn.execute('pragma query_only=on')
  row=cn.execute('select count(*) from ZIMPORTED where lower(ZUUID)=? and ZIDENTIFIER=?',(rid,BID)).fetchone()[0]
  total=cn.execute('select count(*) from ZIMPORTED where ZIDENTIFIER=?',(BID,)).fetchone()[0]
  need(row==total==1,'wrongLibraryRows')
 restored.mkdir();v=json.loads(call([binary,'verify',store,rid,'-'],90,'CAS-validation'))
 need(v['error']==0 and v['seal']==seal,'invalidCAS')
 v=json.loads(call([binary,'restore',store,rid,restored],90,'CAS-restore'));need(v['error']==0,'couldNotRestore')
 app=restored/'IMUNavigator.app';need(app.is_dir() and plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']==BID,'wrongRestoredApp')
 count,digest=tree_hash(app);need(count==31 and digest==TREE,'restoredBytesDifferFromOfficialIPA')
 return dict(stableDatabaseRow=True,verifiedOriginalBytes=size,verifiedOriginalSHA256=sha,restoredFiles=count,restoredTreeSHA256=digest)
def xc(bundle,name):
 def read(x):return json.loads(call(['xcrun','xcresulttool','get','test-results',x,'--path',bundle],70,'xcresult-report'))
 s=read('summary');need(s['failedTests']==0 and s['passedTests']==1 and s['skippedTests']==0,'wrongXCTestCounts')
 def walk(nodes):
  for n in nodes:
   if n.get('nodeType')=='Test Case':yield n
   else:yield from walk(n.get('children',[]))
 cases=list(walk(read('tests')['testNodes']));need(len(cases)==1 and name in str(cases[0].get('nodeIdentifier',cases[0].get('name'))) and str(cases[0]['result']).lower()=='passed','wrongXCTestMethod')
def main():
 ap=argparse.ArgumentParser();ap.add_argument('--derived',required=True,type=P);ap.add_argument('--result',required=True,type=P);ap.add_argument('--simulator-only',action='store_true',help='isolated candidate verifier: no device IPA provenance or release claim');a=ap.parse_args()
 out=a.result.resolve();dd=a.derived.resolve()
 need(platform.system()=='Darwin' and platform.machine()=='x86_64' and os.getenv('RUNNER_ARCH')=='X64','requiresStandardIntelSimulator')
 need(dd==(P(os.environ['RUNNER_TEMP'])/'feather-p2-ui/derived').resolve() and out.parent.is_dir() and not out.exists() and not out.is_relative_to(ROOT),'freshExternalResultsRequired')
 p2=p2module();deviceArtifact=None if a.simulator_only else p2.ci_input();src=call(['git','-C',ROOT,'rev-parse','HEAD']);need(src==os.getenv('GITHUB_SHA'),'sourceSHA')
 specs=list((dd/'Build/Products').glob('*.xctestrun'));need(len(specs)==1,'wrongXCTestBundle')
 report={'source':src,'run':os.getenv('GITHUB_RUN_ID'),'configuration':'actual Release iOS simulator UI','deviceArtifact':deviceArtifact,'cases':{},'network':'official public HTTPS asset URL typed into Library; no credentials, ATS override or injected download','physicalIOS':False,'installationOrSigningExercised':False}
 if a.simulator_only:
  need(os.getenv('GITHUB_REF')=='refs/heads/fix/p12-url-recovery' and os.getenv('GITHUB_REPOSITORY','').lower()=='raycsec/feather-performance','incorrectProbeBranch')
  report['deviceArtifact']=None;report['scope']='candidate simulator only; no device IPA built or released'
 device=None
 try:
  with tempfile.TemporaryDirectory(prefix='feather-p9-url-') as tmp:
   t=P(tmp);binary=t/'snapshot'
   call(['xcrun','--sdk','macosx','clang','-std=gnu11','-O1','-IFeather/Backend/Snapshots','Tests/PackageURLImport/cas-stage.c','Feather/Backend/Snapshots/FeatherSnapshot.c','-lz','-o',binary],120,'native-CAS-auditor')
   app=dd/'Build/Products/Release-iphonesimulator/Feather.app'
   need(plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']=='com.raysec.feather','wrongProduct')
   for tag,file,size,sha in ASSETS:
    case={'result':'failed'};device=None
    # Leave independent time for the other case and exact-device deletion.
    token=CASE_DEADLINE.set(time.monotonic()+25*60)
    try:
     # Independent fresh simulator for each public package. A failed installation
     # in the first case must not prevent the second via an uninstall failure.
     device=call(['xcrun','simctl','create','Feather-P9-URL-'+str(uuid.uuid4()),'com.apple.CoreSimulator.SimDeviceType.iPhone-17','com.apple.CoreSimulator.SimRuntime.iOS-26-2'],80,'createSimulator')
     need(re.fullmatch('[a-fA-F0-9-]{36}',device),'unexpectedSimulator')
     call(['xcrun','simctl','boot',device],150,'boot')
     call(['xcrun','simctl','bootstatus',device,'-b'],520,'bootstatus')
     call(['xcrun','simctl','install',device,app],240,'installSimulatorProduct')
     # Distinguish simulator/app startup failure from XCTest bootstrap. No URL,
     # fixture, job or user preference is seeded. Terminate before the real test.
     phaseStart=time.monotonic()
     call(['xcrun','simctl','launch',device,'com.raysec.feather'],75,'coldLaunchProduct')
     call(['xcrun','simctl','terminate',device,'com.raysec.feather'],40,'terminatePreflightProduct')
     case['productLaunchPreflightSeconds']=round(time.monotonic()-phaseStart,2)
     b=t/(tag+'.xcresult');name=METHODS[tag]
     call(['xcodebuild','test-without-building','-xctestrun',specs[0],'-destination','platform=iOS Simulator,id='+device,
           '-only-testing:FeatherSmoke/FeatherSmoke/'+name,'-parallel-testing-enabled','NO','-test-timeouts-enabled','YES',
           '-maximum-test-execution-time-allowance','250','-resultBundlePath',b],650,'release-ui-execution')
     xc(b,name)
     root=p2.native.checked(P(call(['xcrun','simctl','get_app_container',device,'com.raysec.feather','data'])),device)
     case.update(attest_db(root/'Library/Application Support',size,sha,t/(tag+'-restored'),binary))
     job=observed_job(root);case['originalDownloadJob']=job
     need(job.get('status')=='succeeded' and job.get('receivedPackageBytes')==size,'receiptNotVisibleInDownloadHistory')
     case['result']='passed'
    except (StageError,subprocess.TimeoutExpired,OSError,ValueError,KeyError,sqlite3.Error) as e:
     case['stage']=str(e) if isinstance(e,StageError) else type(e).__name__
     if device and re.fullmatch('[a-fA-F0-9-]{36}',device):
      try:
       runner=p2.native.checked(P(call(['xcrun','simctl','get_app_container',device,RUNNER_BID,'data'],15,'runnerContainer')),device)
       case['runnerStep']=observed_test_step(runner/'Documents/url-import-step.txt')
      except (StageError,OSError,ValueError,p2.native.Stop):case['runnerStep']=None
     # A failure may originate before the transfer, during receipt or in the parser.
     # Only read the exact disposable app if it exists. Never substitute a log for passing XCTest.
     try:
      need(device and re.fullmatch('[a-fA-F0-9-]{36}',device),'noCreatedSimulator')
      observed=p2.native.checked(P(call(['xcrun','simctl','get_app_container',device,'com.raysec.feather','data'],20)),device)
      case['originalDownloadJob']=observed_job(observed)
     except (StageError,subprocess.TimeoutExpired,OSError,ValueError,KeyError,p2.native.Stop): pass
    finally:
     CASE_DEADLINE.reset(token)
     if device and re.fullmatch('[a-fA-F0-9-]{36}',device):
      try:call(['xcrun','simctl','shutdown',device],55,'shutdownSimulator')
      except (StageError,OSError):pass # Deletion itself is the mandatory cleanup.
      try:call(['xcrun','simctl','delete',device],75,'deleteSimulator');case['disposableSimulatorDeleted']=True
      except (StageError,OSError):
       case.update(result='failed',cleanup='deleteSimulator-failed',disposableSimulatorDeleted=False)
     device=None
    report['cases'][tag]=case;print('P9 actual URL import',tag,case['result'],case.get('stage','verified'),flush=True)
 except (StageError,subprocess.TimeoutExpired,OSError,ValueError) as e:
  report['infrastructure']=str(e) if isinstance(e,StageError) else type(e).__name__
 finally:
  with out.open('x') as f:json.dump(report,f,indent=2);f.write('\n')
 need(all(report['cases'].get(tag,{}).get('result')=='passed' for tag in METHODS),'oneOrMoreURLCasesNotVerified')
if __name__=='__main__':main()
