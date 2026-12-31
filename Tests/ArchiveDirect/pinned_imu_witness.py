"""Fetch only two fixed, public, original IMU 424 test IPAs into disposable storage.
Never receives credentials, user-chosen URLs, third-party applications or account content.
"""
import datetime,hashlib,json,os,pathlib,re,subprocess,sys,tempfile,urllib.parse,urllib.request
P=pathlib.Path
BASE='https://github.com/raycsec/IMUNavigator/releases/download/v4.2.4-b424-beta.1/'
FILES=[
 ('IMUNavigator_Feather_STORE.ipa',36883655,'837b900c50d5a156c26153fa8a5e80fecc8d43d1ababf0096a91f75fe9325693'),
 ('IMUNavigator_Unsigned.ipa',25397096,'b51195c466dcf541296588f90c1ceb680414fb6404c02a23e83ed3e562a70115')]
HOSTS={'github.com','release-assets.githubusercontent.com','objects.githubusercontent.com'}
def permitted(url):
 p=urllib.parse.urlsplit(url)
 return p.scheme=='https' and p.hostname in HOSTS and p.port in (None,443) and p.username is None and p.password is None
class Redirect(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,req,fp,code,msg,headers,new):
  if not permitted(new): raise ValueError('Unexpected public asset redirect')
  return super().redirect_request(req,fp,code,msg,headers,new)
def main():
 exe,output=map(lambda x:P(x).resolve(),sys.argv[1:]);repo=P(__file__).resolve().parents[2];sha=subprocess.check_output(['git','-C',str(repo),'rev-parse','HEAD'],text=True).strip()
 if output.exists() or output.is_relative_to(repo) or not exe.is_file():raise SystemExit('Fresh external evidence and compiled fixture reader required')
 if os.getenv('GITHUB_SHA') not in (None,sha):raise SystemExit('Wrong source revision for real package witness')
 opener=urllib.request.build_opener(Redirect())
 with tempfile.TemporaryDirectory(prefix='feather-imu-public-') as tmp:
  paths=[]
  for name,size,h in FILES:
   local=P(tmp)/name
   try:
    with opener.open(urllib.request.Request(BASE+name,headers={'User-Agent':'Feather-public-compatibility-check','Accept':'application/octet-stream'}),timeout=75) as resp, local.open('xb') as dest:
     if resp.status!=200 or not permitted(resp.geturl()):raise ValueError('wrong HTTP response')
     dig=hashlib.sha256();count=0
     while chunk:=resp.read(256<<10):
      count+=len(chunk)
      if count>size:raise ValueError('Oversized')
      dest.write(chunk);dig.update(chunk)
    if (count,dig.hexdigest())!=(size,h):raise ValueError('Mismatched public bytes')
   except Exception as e:raise SystemExit('Public '+name+' unavailable or did not match its pinned size/digest ('+type(e).__name__+'); no candidate pass.') from None
   local.chmod(0o444);paths.append(local)
  rem=subprocess.run([sys.executable,'-B',str(repo/'Tests/ArchiveDirect/time_extra.py'),str(exe),'--pair',*map(str,paths)],text=True,capture_output=True)
  if rem.returncode:raise SystemExit('Full CAS verify/restore for public inputs failed ('+str(rem.returncode)+')')
  rows=json.loads(rem.stdout);assert len(rows)==2 and all(x['verifiedZipEntries']==47 and x['files']==31 and x['logicalVerifiedBytes']==36872167 for x in rows)
  assert [x['sha256'] for x in rows]==[f[2] for f in FILES] and rows[0]['independentTreeSha256']==rows[1]['independentTreeSha256']
 with output.open('x') as f:json.dump({'source':sha,'host':sys.platform,'sourceWasSignedOrExecuted':False,'physicalIOSVerified':False,'date':datetime.datetime.now(datetime.timezone.utc).isoformat(),'caseResults':rows},f,indent=2);f.write('\n')
 print('PASS: two exact public 424 archives, all 47 records and 31 restored files each; never run/installed.')
if __name__=='__main__':main()
