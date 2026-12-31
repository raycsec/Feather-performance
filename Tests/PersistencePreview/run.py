"""Isolated tests on an exact product checkout, never patch the distributed app or original worktree."""
import argparse,hashlib,json,os,pathlib,platform,subprocess,sys,tempfile
import datetime
P=pathlib.Path
root=P(__file__).resolve().parents[2]
def main():
    ap=argparse.ArgumentParser();ap.add_argument('--portable-only',action='store_true');ap.add_argument('--result',required=True,type=P);a=ap.parse_args()
    if not a.portable_only and sys.platform!='darwin':raise SystemExit('Real Apple Core Data required.')
    dest=a.result.resolve()
    if dest.is_relative_to(root) or dest.exists():raise SystemExit('Use a fresh result path outside the product tree.')
    manifest=json.loads((root/'Tests/PersistencePreview/manifest.json').read_text())
    sha=subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD'],text=True).strip()
    if os.getenv('GITHUB_SHA') and sha!=os.getenv('GITHUB_SHA'):raise SystemExit('Candidate SHA mismatch')
    rows=[]
    with tempfile.TemporaryDirectory(prefix='Feather-isolated-storage-') as tmp:
        w=P(tmp)/'isolated';ext=P(tmp)/'fake';ext.mkdir()
        subprocess.run(['git','-C',str(root),'worktree','add','--quiet','--detach',str(w),sha],check=True)
        try:
            for item in manifest['patches']:
                f=root/'Tests/PersistencePreview'/item['file']
                if hashlib.sha256(f.read_bytes()).hexdigest()!=item['sha256']:raise ValueError('patch checksum mismatch')
                subprocess.run(['git','apply','--whitespace=error','--check',str(f)],cwd=w,check=True)
                subprocess.run(['git','apply',str(f)],cwd=w,check=True)
            cmds=[('preset-startup', [sys.executable,'-B','Tests/Storage/test_store_startup.py']),
                  ('retirement-contract',[sys.executable,'-B','Tests/CertificateRetirement/test_contract.py']),
                  ('startup', ['bash','Tests/StoreStartup/run.sh'])]
            if not a.portable_only:cmds += [('retirement-apple',['bash','Tests/CertificateRetirement/run.sh']),
                ('combined-old-store-migration-outbox-restart',['bash','Tests/PersistencePreview/combined-macos.sh',str(ext)])]
            for name,cmd in cmds:
                try:rc=subprocess.run(cmd,cwd=w,timeout=150,env={**os.environ,'PYTHONDONTWRITEBYTECODE':'1'}).returncode
                except subprocess.TimeoutExpired:rc=124
                print('ISOLATED',name,rc,flush=True);rows.append({'case':name,'exit':rc})
        finally:
            subprocess.run(['git','-C',str(root),'worktree','remove','--force',str(w)],check=True)
    result={'product_sha':sha,'mode':'portable-contract-only' if a.portable_only else 'real-macos-coredata',
            'product_not_patched':True,'prototype_manifest':manifest,'platform':platform.platform(),'results':rows,
            'physical_ios':'not tested','contains_real_credentials':False}
    dest.write_text(json.dumps(result,indent=2)+'\n')
    return int(any(row['exit']!=0 for row in rows))
if __name__=='__main__':sys.exit(main())
