#!/usr/bin/env python3
"""Opt-in real ActivityKit on a NEW simulator. Instrumented test-only build; never runs against a user's device."""
import argparse, json, os, pathlib, platform, re, shutil, subprocess, sys, tempfile, uuid
P=pathlib.Path
root=P(__file__).resolve().parents[2]
def run(cmd,*,cwd=None,read=False,timeout=90):
    return subprocess.run(cmd,cwd=cwd,check=True,text=True,stdout=subprocess.PIPE if read else None,timeout=timeout).stdout
def main():
    ap=argparse.ArgumentParser();ap.add_argument('--result',type=P,required=True)
    ap.add_argument('--spm',type=P,required=True,help='Already resolved pinned Swift package checkout from an authorized CI build')
    args=ap.parse_args();out=args.result.resolve();spm=args.spm.resolve()
    if sys.platform!='darwin':raise SystemExit(77)
    if out.exists() or out.is_relative_to(root) or not (spm/'checkouts').is_dir():raise SystemExit('Fresh external report path and resolved SPM checkout required.')
    sha=run(['git','rev-parse','HEAD'],cwd=root,read=True).strip()
    if run(['git','status','--porcelain','--untracked-files=no','--ignore-submodules=dirty'],cwd=root,read=True).strip():raise SystemExit('A clean candidate is required.')
    device=None
    with tempfile.TemporaryDirectory(prefix='Feather-ActivityKit-') as tmp:
        w=P(tmp)/'probe';build=P(tmp)/'derived'
        # All hardlinked objects are immutable Git data. Nothing from the
        # caller's uncommitted source, private simulator or user files is read.
        def local_checkout(source,target,oid):
            run(['git','clone','--quiet','--no-checkout','--local',str(source),str(target)])
            run(['git','checkout','--quiet','--detach',oid],cwd=target)
            if run(['git','rev-parse','HEAD'],cwd=target,read=True).strip()!=oid:
                raise SystemExit('Unexpected checkout identity')
            raw=subprocess.check_output(['git','-C',str(target),'ls-tree','-r','-z',oid])
            for rec in raw.split(b'\0'):
                if not rec:continue
                meta,path=rec.split(b'\t',1);mode,kind,revision=meta.decode('ascii').split()
                if mode!='160000':continue
                rel=P(os.fsdecode(path))
                if kind!='commit' or rel.is_absolute() or '..' in rel.parts or not (source/rel/'.git').exists():
                    raise SystemExit('Initialize every pinned submodule before running the local probe.')
                local_checkout(source/rel,target/rel,revision)
        local_checkout(root,w,sha)
        try:
            run(['bash','Scripts/prepare-performance.sh'],cwd=w,timeout=160)
            src=w/'Feather/FeatherApp.swift';s=src.read_text();hook='if #available(iOS 16.1, *) { JobLiveActivity.shared.start() }'
            assert s.count(hook)==1
            src.write_text(s.replace(hook,hook+'\n\t\t#if targetEnvironment(simulator)\n\t\tif #available(iOS 16.2, *) { FeatherRuntimeActivityProbe.install() }\n\t\t#endif'))
            shutil.copyfile(w/'Tests/ActivityApple/RuntimeProbe.swift',w/'Feather/RuntimeActivityTestOnly.swift')
            device=run(['xcrun','simctl','create','Feather-Activity-Probe-'+os.urandom(4).hex(),'com.apple.CoreSimulator.SimDeviceType.iPhone-17','com.apple.CoreSimulator.SimRuntime.iOS-26-2'],read=True).strip()
            if str(uuid.UUID(device)).lower()!=device.lower():raise SystemExit('Unexpected simulator ID')
            run(['xcrun','simctl','boot',device]);run(['xcrun','simctl','bootstatus',device,'-b'],timeout=240)
            run(['xcodebuild','-quiet','-project','Feather.xcodeproj','-scheme','Feather','-configuration','Release','-destination','platform=iOS Simulator,id='+device,'-derivedDataPath',str(build),'-clonedSourcePackagesDirPath',str(spm),'-onlyUsePackageVersionsFromResolvedFile','ARCHS='+platform.machine(),'ONLY_ACTIVE_ARCH=YES','CODE_SIGN_STYLE=Manual','CODE_SIGN_IDENTITY=-','DEVELOPMENT_TEAM=','build'],cwd=w,timeout=2400)
            app=build/'Build/Products/Release-iphonesimulator/Feather.app'
            if not (app/'PlugIns/FeatherActivity.appex/FeatherActivity').is_file():raise SystemExit('Missing actual extension')
            run(['xcrun','simctl','install',device,str(app)],timeout=150)
            run(['xcrun','simctl','launch',device,'com.raysec.feather','--feather-runtime-activity-probe'])
            container=P(run(['xcrun','simctl','get_app_container',device,'com.raysec.feather','data'],read=True).strip())
            j=container/'Documents/Activity-runtime-result.json'
            import time
            deadline=time.monotonic()+85
            while not j.exists() and time.monotonic()<deadline:time.sleep(.4)
            if not j.is_file() or j.stat().st_size>16384:raise SystemExit('No runtime result recorded; not a pass.')
            data=json.loads(j.read_text())
            required=['observed-request-25-of-200','one-custom-activity-two-jobs','phase-without-fabricated-fraction','same-activity-switched-to-unknown-total','os-ended-with-interrupted-snapshot']
            if data.get('result')=='not-available':raise SystemExit(77)
            if data.get('result')!='passed' or data.get('checks')!=required:raise SystemExit('Runtime ActivityKit contract failed at '+str(data.get('lastStage')))
            out.write_text(json.dumps({**data,'source':sha,'machine':platform.machine(),'testOnly':True},indent=2)+'\n')
        finally:
            if device and re.fullmatch(r'[A-Fa-f0-9-]{36}',device):
                subprocess.run(['xcrun','simctl','shutdown',device],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
                subprocess.run(['xcrun','simctl','delete',device],check=True)
if __name__=='__main__':main()
