#!/usr/bin/env python3
"""Small/boundary portable gates at one exact clean source tree. No external downloads or real apps."""
import argparse, concurrent.futures, datetime, hashlib, json, os, pathlib, platform, shutil, subprocess, sys, time
P=pathlib.Path
root=P(__file__).resolve().parents[2]
SHELLS=['ExternalAppTree','ArchiveIO','ArchiveDirect','ArchiveIdentity','SnapshotIPA','OTATransport','ByteReporting','Operations','Diagnostics','Activity','SpaceSurvey','LibraryMarkers','DownloadInbox','SourceBatch']
PYTHON=['Performance2/test_fragments.py','Performance2/AppleHost/test_attest.py','ExternalAppWords/test_catalog.py','ExternalAppPicker/test_program.py','ExternalAppPicker/test_external_open.py','P2UI/test_gate.py','P3UI/test_gate.py','VirtualOTA/test_virtual.py','NoPromotions/verify.py','LegacyAttachments/check.py','Localization/check_feature_catalogs.py','Localization/check_main_feature_keys.py','Localization/check_lookup_routes.py','Storage/test_store_startup.py']
def main():
    p=argparse.ArgumentParser();p.add_argument('--records',type=P,required=True);p.add_argument('--minizip',type=P,required=True);p.add_argument('--parallel',type=int,choices=(1,2),default=2);a=p.parse_args()
    out=a.records.resolve();z=a.minizip.resolve()
    if out.is_relative_to(root):raise SystemExit('Store logs outside the tree.')
    out.mkdir(parents=True,exist_ok=False)
    if not shutil.which('swiftc'):raise SystemExit('Swift is required: do not report a native-only subset.')
    for row in (root/'Tests/ArchiveIO/minizip.sha256').read_text().splitlines():
        sha,name=row.split('  ',1);assert hashlib.sha256((z/name).read_bytes()).hexdigest()==sha
    def git(*args):return subprocess.check_output(['git','-C',str(root),*args],text=True).strip()
    sha=git('rev-parse','HEAD');assert not git('status','--porcelain','--untracked-files=no')
    env={**os.environ,'MINIZIP_DIR':str(z),'PYTHONDONTWRITEBYTECODE':'1'}
    py=[sys.executable,'-B'];qs=[(n,root,['bash','Tests/'+n+'/run.sh']) for n in SHELLS]
    qs+= [(n.replace('/','-'),root,py+['Tests/'+n]) for n in PYTHON]
    qs+=[('P3-directory-native',root/'Tests/P3DirectoryReview',py+['-m','unittest','discover','-v']),
         ('Snapshot-native',root/'Tests/Snapshots',py+['-m','unittest','discover','-v']),
         ('Localization-regressions',root,py+['-m','unittest','discover','-s','Tests/Localization','-p','test_*.py']),
         ('Storage-startup-spec-only',root,['swift','Tests/StorageStartupProposal/main.swift'])]
    for _,cwd,args in qs:
        if args[0]=='bash':assert (cwd/args[1]).is_file()
    def run(spec):
        n,cwd,args=spec;t=time.monotonic();log=out/(n+'.log')
        with log.open('w') as f:
            try:code=subprocess.run(args,cwd=cwd,env=env,stdout=f,stderr=subprocess.STDOUT,timeout=440).returncode
            except subprocess.TimeoutExpired:code=124
            except OSError as e:f.write(str(e));code=127
        line={'gate':n,'exit':code,'seconds':round(time.monotonic()-t,3),'log_sha256':hashlib.sha256(log.read_bytes()).hexdigest()}
        print(n,code,flush=True);return line
    with concurrent.futures.ThreadPoolExecutor(max_workers=a.parallel) as ex:results=list(ex.map(run,qs))
    assert git('rev-parse','HEAD')==sha and not git('status','--porcelain','--untracked-files=no')
    report={'source':sha,'date':datetime.datetime.now(datetime.timezone.utc).isoformat(), 'host':platform.platform(),
        'swift':subprocess.check_output(['swiftc','--version'],text=True).strip(),'pinned_minizip':'2.1.2 (checked)',
        'scope':'Portable gates only, includes a separate state-machine design/spec. Explicit long/Apple/device tests may be skipped within these modules; do not infer physical signing, TLS, Files UI or iOS running from zero exit statuses.',
        'results':results,'passed':sum(r['exit']==0 for r in results),'total':len(results)}
    (out/'summary.json').write_text(json.dumps(report,indent=2)+'\n');return int(report['passed']!=report['total'])
if __name__=='__main__':sys.exit(main())
