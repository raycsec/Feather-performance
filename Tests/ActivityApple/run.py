#!/usr/bin/env python3
"""Opt-in real ActivityKit on a NEW simulator. Instrumented test-only build; never runs against a user's device."""
import argparse, contextlib, hashlib, http.server, json, os, pathlib, platform, re, shutil, subprocess, sys, tempfile, threading, time, uuid
P=pathlib.Path
root=P(__file__).resolve().parents[2]
def run(cmd,*,cwd=None,read=False,timeout=90):
    return subprocess.run(cmd,cwd=cwd,check=True,text=True,stdout=subprocess.PIPE if read else None,timeout=timeout).stdout
@contextlib.contextmanager
def loopback_fixture():
    # Never serve arbitrary files, bind only loopback, and intentionally don't
    # complete before the process/ownership checks. No external traffic.
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self,*_): pass
        def do_GET(self):
            if self.path!='/fixture.ipa':self.send_error(404);return
            size=64*1024*1024;block=b'X'*(32*1024)
            self.send_response(200);self.send_header('Content-Length',str(size));self.send_header('Content-Type','application/octet-stream');self.end_headers()
            try:
                for _ in range(size//len(block)):
                    self.wfile.write(block); self.wfile.flush();time.sleep(.08)
            except (BrokenPipeError,ConnectionResetError):pass
    server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler);server.daemon_threads=True
    thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
    try:yield 'http://127.0.0.1:'+str(server.server_port)+'/fixture.ipa'
    finally:server.shutdown();server.server_close();thread.join(3)
def wait_file(p,seconds):
    deadline=time.monotonic()+seconds
    while not p.exists() and time.monotonic()<deadline:time.sleep(.25)
    if not p.is_file() or p.stat().st_size>16384:raise SystemExit('No bounded runtime report; not a pass.')
    return json.loads(p.read_text())
def launch(device,*args):
    out=run(['xcrun','simctl','launch',device,'com.raysec.feather',*args],read=True)
    match=re.search(r':\s*(\d+)\s*$',out)
    if not match:raise SystemExit('No verified launched simulator process')
    return match.group(1)
def main():
    ap=argparse.ArgumentParser();ap.add_argument('--result',type=P,required=True)
    ap.add_argument('--spm',type=P,required=True,help='Already resolved pinned Swift package checkout from an authorized CI build')
    ap.add_argument('--relaunch-result',type=P,help='Optional separate real background-daemon/ActivityKit reattachment test in this disposable simulator only.')
    ap.add_argument('--reuse-finished-ci-derived',type=P,help='Only the completed, disposable Intel UI job DerivedData after all its evidence is collected.')
    args=ap.parse_args();out=args.result.resolve();spm=args.spm.resolve()
    reused=args.reuse_finished_ci_derived.resolve() if args.reuse_finished_ci_derived else None
    if reused:
        runner=P(os.environ.get('RUNNER_TEMP','/unavailable')).resolve()
        if os.getenv('GITHUB_REPOSITORY','').lower()!='raycsec/feather-performance' or reused.resolve()!=(runner/'feather-p2-ui/derived').resolve():
            raise SystemExit('Wrong disposable CI derived directory')
        if not (reused/'Build/Products/Release-iphonesimulator/Feather.app/Feather').is_file():raise SystemExit('No completed simulator product to reuse')

    relaunch=args.relaunch_result.resolve() if args.relaunch_result else None
    if relaunch and (relaunch==out or relaunch.exists() or relaunch.is_relative_to(root)):raise SystemExit('Fresh separate external relaunch result required.')
    if sys.platform!='darwin':raise SystemExit(77)
    if out.exists() or out.is_relative_to(root) or not (spm/'checkouts').is_dir():raise SystemExit('Fresh external report path and resolved SPM checkout required.')
    sha=run(['git','rev-parse','HEAD'],cwd=root,read=True).strip()
    if run(['git','status','--porcelain','--untracked-files=no','--ignore-submodules=dirty'],cwd=root,read=True).strip():raise SystemExit('A clean candidate is required.')
    device=None
    with tempfile.TemporaryDirectory(prefix='Feather-ActivityKit-') as tmp:
        w=P(tmp)/'probe';build=reused or (P(tmp)/'derived')
        binary=build/'Build/Products/Release-iphonesimulator/Feather.app/Feather'
        before=hashlib.file_digest(binary.open('rb'),'sha256').hexdigest() if reused else None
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
            src.write_text(s.replace(hook,hook+'\n\t\t#if targetEnvironment(simulator)\n\t\tif #available(iOS 16.2, *) { FeatherRuntimeActivityProbe.install(); FeatherRuntimeRelaunchProbe.install() }\n\t\t#endif'))
            shutil.copyfile(w/'Tests/ActivityApple/RuntimeProbe.swift',w/'Feather/RuntimeActivityTestOnly.swift')
            shutil.copyfile(w/'Tests/ActivityApple/RelaunchProbe.swift',w/'Feather/RelaunchActivityTestOnly.swift')
            device=run(['xcrun','simctl','create','Feather-Activity-Probe-'+os.urandom(4).hex(),'com.apple.CoreSimulator.SimDeviceType.iPhone-17','com.apple.CoreSimulator.SimRuntime.iOS-26-2'],read=True).strip()
            if str(uuid.UUID(device)).lower()!=device.lower():raise SystemExit('Unexpected simulator ID')
            run(['xcrun','simctl','boot',device]);run(['xcrun','simctl','bootstatus',device,'-b'],timeout=240)
            run(['xcodebuild','-quiet','-project','Feather.xcodeproj','-scheme','Feather','-configuration','Release','-destination','platform=iOS Simulator,id='+device,'-derivedDataPath',str(build),'-clonedSourcePackagesDirPath',str(spm),'-onlyUsePackageVersionsFromResolvedFile','ARCHS='+platform.machine(),'ONLY_ACTIVE_ARCH=YES','CODE_SIGN_STYLE=Manual','CODE_SIGN_IDENTITY=-','DEVELOPMENT_TEAM=','build'],cwd=w,timeout=2400)
            app=build/'Build/Products/Release-iphonesimulator/Feather.app'
            if not (app/'PlugIns/FeatherActivity.appex/FeatherActivity').is_file():raise SystemExit('Missing actual extension')
            if before and hashlib.file_digest(binary.open('rb'),'sha256').hexdigest()==before:
                raise SystemExit('The test-only host was not rebuilt; a cached release cannot satisfy the probe')
            run(['xcrun','simctl','install',device,str(app)],timeout=150)
            run(['xcrun','simctl','launch',device,'com.raysec.feather','--feather-runtime-activity-probe'])
            container=P(run(['xcrun','simctl','get_app_container',device,'com.raysec.feather','data'],read=True).strip())
            j=container/'Documents/Activity-runtime-result.json'
            data=wait_file(j,85)
            required=['observed-request-25-of-200','one-custom-activity-two-jobs','phase-without-fabricated-fraction','same-activity-switched-to-unknown-total','os-ended-with-interrupted-snapshot']
            if data.get('result')=='not-available':raise SystemExit(77)
            if data.get('result')!='passed' or data.get('checks')!=required:raise SystemExit('Runtime ActivityKit contract failed at '+str(data.get('lastStage')))
            out.write_text(json.dumps({**data,'source':sha,'machine':platform.machine(),'testOnly':True},indent=2)+'\n')
            if relaunch:
                run(['xcrun','simctl','terminate',device,'com.raysec.feather']) # No real network job yet.
                with loopback_fixture() as url:
                    first=launch(device,'--feather-runtime-reconnect-first',url)
                    begin=wait_file(container/'Documents/Activity-reconnect-started.json',85)
                    if begin.get('result')=='not-available':raise SystemExit(77)
                    if begin.get('result')!='download-and-first-binding-observed':raise SystemExit('Real download/start missing; stage='+str(begin.get('stage')))
                    time.sleep(.7) # First test deliberately exited itself after persisting its marker.
                    second=launch(device,'--feather-runtime-reconnect-second')
                    if second==first:raise SystemExit('No distinct relaunched process')
                    end=wait_file(container/'Documents/Activity-reconnected.json',90)
                    if end.get('result')=='not-available':raise SystemExit(77)
                    if end.get('result')!='passed' or end.get('containsIdentifiers') is not False:
                        raise SystemExit('No verified daemon reattachment: stage='+str(end.get('stage')))
                    relaunch.write_text(json.dumps({'source':sha,'testOnly':True,'fixture':'bounded slow loopback',
                        'evidence':'two distinct simulator processes, original ActivityKit object ID, actual matched daemon generation, advancing real counters and observed cancellation',
                        'physicalDevice':False,'systemVisualsInspected':False,'forceQuitTested':False},indent=2)+'\n')
        finally:
            if device and re.fullmatch(r'[A-Fa-f0-9-]{36}',device):
                subprocess.run(['xcrun','simctl','shutdown',device],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
                subprocess.run(['xcrun','simctl','delete',device],check=True)
if __name__=='__main__':main()
