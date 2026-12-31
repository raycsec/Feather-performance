#!/usr/bin/env python3
"""Exercise the checked-out production storage code. Never patch a copy or touch user data."""
import argparse,datetime,json,os,pathlib,platform,subprocess,sys,tempfile
P=pathlib.Path
ROOT=P(__file__).resolve().parents[2]
def git(*args):
    return subprocess.check_output(['git','-C',str(ROOT),*args],text=True).strip()
def main():
    p=argparse.ArgumentParser();p.add_argument('--portable-only',action='store_true');p.add_argument('--result',required=True,type=P);a=p.parse_args()
    out=a.result.resolve()
    if out.is_relative_to(ROOT) or out.exists():raise SystemExit('Provide a fresh external report path.')
    if not a.portable_only and sys.platform!='darwin':raise SystemExit('Core Data must run on a real Apple host.')
    sha=git('rev-parse','HEAD')
    if os.getenv('GITHUB_SHA') and sha!=os.environ['GITHUB_SHA']:raise SystemExit('Candidate SHA mismatch')
    if git('status','--porcelain','--untracked-files=no','--ignore-submodules=dirty'):raise SystemExit('Only a committed product candidate is admissible.')
    cases=[('actual-launch-routes',[sys.executable,'-B','Tests/Storage/test_store_startup.py']),
           ('retirement-contract',[sys.executable,'-B','Tests/CertificateRetirement/test_contract.py']),
           ('single-store-startup',['bash','Tests/StoreStartup/run.sh'])]
    rows=[]
    with tempfile.TemporaryDirectory(prefix='Feather-product-storage-') as f:
        if not a.portable_only:cases += [
            ('retirement-apple',['bash','Tests/CertificateRetirement/run.sh']),
            ('combined-old-store-migration-outbox-restart',['bash','Tests/PersistencePreview/combined-macos.sh',f])]
        for name,cmd in cases:
            try: rc=subprocess.run(cmd,cwd=ROOT,timeout=180,env={**os.environ,'PYTHONDONTWRITEBYTECODE':'1'}).returncode
            except subprocess.TimeoutExpired:rc=124
            print('PRODUCT_STORAGE',name,rc,flush=True);rows.append({'case':name,'exit':rc})
    if git('rev-parse','HEAD')!=sha:raise SystemExit('Candidate changed.')
    report={'source':sha,'mode':'portable-contract-only' if a.portable_only else 'macos-real-core-data',
        'checkout':'production source/model, no applied or extracted preview patches','prototype':False,
        'sourceTree':git('rev-parse',sha+':Feather/Backend/Storage'),'physicalIOSVerified':False,'usesRealCredentials':False,
        'host':platform.platform(),'results':rows,'utc':datetime.datetime.now(datetime.timezone.utc).isoformat()}
    with out.open('x') as out_file: json.dump(report,out_file,indent=2);out_file.write('\n')
    return int(any(x['exit']!=0 for x in rows))
if __name__=='__main__':sys.exit(main())
