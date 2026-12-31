"""Opt-in, fixed public Feather test assets only; never print redirect tokens or retain packages."""
import argparse, hashlib, json, os, pathlib, platform, plistlib, subprocess, tempfile, uuid, zipfile
P=pathlib.Path
PREFIX='https://github.com/raycsec/IMUNavigator/releases/'
ASSETS=[
 ('ordinary','IMUNavigator_Unsigned.ipa',25397096,'b51195c466dcf541296588f90c1ceb680414fb6404c02a23e83ed3e562a70115'),
 ('store','IMUNavigator_Feather_STORE.ipa',36883655,'837b900c50d5a156c26153fa8a5e80fecc8d43d1ababf0096a91f75fe9325693')]
def h(p):
 with p.open('rb') as f:return hashlib.file_digest(f,'sha256').hexdigest()
def invoke(*args,**env):
 p=subprocess.run(list(map(str,args)),stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,timeout=135,env={**os.environ,**env})
 lines=p.stdout.splitlines()
 if not lines: raise RuntimeError(f'{P(args[0]).name} produced no receipt (exit {p.returncode}); no positive transport/import result')
 try: parsed=json.loads(lines[-1])
 except json.JSONDecodeError as e:raise RuntimeError(f'{P(args[0]).name} produced no structured receipt') from e
 return p.returncode,parsed
def route(t,archive,expected,tools):
 st=t/'store';st.mkdir();uid=str(uuid.uuid4())
 rc,plan=invoke(tools/'direct','capture',archive,st,uid,FAR_HASH='1');assert rc==0
 result={'directResult':plan['r'],'originalBytesFingerprinted':plan['hashed']}
 if expected:
  assert plan['hashed']==archive.stat().st_size
 if plan['r'] not in (0,15):
  return result
 assert expected, 'Non-package became eligible'
 if plan['r']==15:
  target=t/'compat';target.mkdir()
  xc,ex=invoke(tools/'extract','extract-pinned',archive,target,FEATHER_TEST_WORKERS='2')
  assert xc==0 and ex['result']==0 and ex['progress_valid'] and ex['total']==ex['done']
  app=target/'Payload/IMUNavigator.app'
  _,capture=invoke(tools/'stage','capture',st,uid,app);assert capture['error']==0 and capture['entries']>0
  result['compatibilityExtractedBytes']=ex['done']
 _,v=invoke(tools/'stage','verify',st,uid,'-');assert v['error']==0
 restore=t/'restored';restore.mkdir()
 _,restored=invoke(tools/'stage','restore',st,uid,restore);assert restored['error']==0
 root=restore/'IMUNavigator.app';assert root.is_dir()
 with zipfile.ZipFile(archive) as z:
  assert z.testzip() is None
  entries={e.filename[len('Payload/IMUNavigator.app/'):]:e for e in z.infolist() if not e.is_dir()}
  assert {p.relative_to(root).as_posix() for p in root.rglob('*') if p.is_file()}==set(entries)
  for name,info in entries.items():
   f=root/name;assert f.stat().st_size==info.file_size and h(f)==hashlib.sha256(z.read(info)).hexdigest()
  bid=plistlib.loads((root/'Info.plist').read_bytes())['CFBundleIdentifier'];assert bid=='com.raysec.IMUNavigator'
 result.update(verifiedRestoredFiles=len(entries),bundleID=bid,seal=v['seal'])
 return result
def run(a):
 mode='p8-baseline' if a.expect_p8 else 'candidate'
 result={'scope':'Foundation URLSession actual public HTTP plus production durable Inbox and native CAS/extractor. No Apple daemon, UIKit, Core Data save or device install claimed by this test.','mode':mode,'host':platform.platform(),'cases':[]}
 with tempfile.TemporaryDirectory(prefix='Feather-public-route-') as tmp:
  path=P(tmp)
  for tag,name,length,sha in [*ASSETS,('release-page','',0,'')]:
   url=PREFIX+('download/v4.2.4-b424-beta.1/'+name if name else 'tag/v4.2.4-b424-beta.1')
   output=path/(tag+'.body');rc,net=invoke(a.tools/'transport',url,output);assert rc==0
   # The page is not an IPA. P8 physically received it before the native ZIP gate.
   if not name and not output.is_file():
    assert 'handoffErrorCode' in net and net.get('status')==200 and net.get('mime')=='text/html'
    result['cases'].append(dict(case=tag,network=net,accepted=False))
    continue
   assert output.is_file() and net.get('status')==200 and net.get('actualBytes')==net.get('receiptBytes')==output.stat().st_size, net
   assert net['sameJob'] and net['hasPublication']
   if name:assert length==output.stat().st_size and h(output)==sha
   else:assert net['mime']=='text/html' and not zipfile.is_zipfile(output)
   origins=[('public-URLSession-to-inbox',output)]
   if name and a.originals:
    local=a.originals/name;assert local.stat().st_size==length and h(local)==sha;origins.append(('original-file',local))
   for origin,source in origins:
    work=path/(tag+'-'+origin);work.mkdir()
    routeResult=route(work,source,bool(name),a.tools)
    if not name:assert routeResult['directResult'] not in (0,15)
    elif tag=='store' and a.expect_p8:assert routeResult['directResult']==1
    else:assert routeResult.get('verifiedRestoredFiles')==31
    row=dict(case=tag,origin=origin,expectedSHA256=sha or None,network=net if origin.startswith('public') else None,route=routeResult)
    result['cases'].append(row);print(tag,origin,routeResult['directResult'],routeResult.get('verifiedRestoredFiles',0),flush=True)
 with a.result.open('x') as f:json.dump(result,f,indent=2);f.write('\n')
if __name__=='__main__':
 ap=argparse.ArgumentParser();ap.add_argument('--tools',required=True,type=P);ap.add_argument('--result',required=True,type=P)
 ap.add_argument('--originals',type=P,help='Optional directory of the same two verified public unsigned IPA files; no other path opened')
 ap.add_argument('--expect-p8',action='store_true',help='Only when qualifying the known archival failure with the P8 native implementation')
 a=ap.parse_args();a.tools=a.tools.resolve();assert not a.result.exists();run(a)
