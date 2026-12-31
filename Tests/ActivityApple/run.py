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
    ap.add_argument('--grant-result',type=P,help='Optional observation of actual OS continued-task grant, not a forced grant.')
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
    grant=args.grant_result.resolve() if args.grant_result else None
    if grant and (grant in (out,relaunch) or grant.exists() or grant.is_relative_to(root)):raise SystemExit('Fresh separate external continued-task report required.')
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
            src.write_text(s.replace(hook,hook+'\n\t\t#if targetEnvironment(simulator)\n\t\tif #available(iOS 16.2, *) { FeatherRuntimeActivityProbe.install(); FeatherRuntimeRelaunchProbe.install() }\n\t\tif #available(iOS 26.0, *) { FeatherRuntimeGrantProbe.install() }\n\t\t#endif'))
            shutil.copyfile(w/'Tests/ActivityApple/RuntimeProbe.swift',w/'Feather/RuntimeActivityTestOnly.swift')
            shutil.copyfile(w/'Tests/ActivityApple/RelaunchProbe.swift',w/'Feather/RelaunchActivityTestOnly.swift')
            shutil.copyfile(w/'Tests/ActivityApple/GrantProbe.swift',w/'Feather/GrantActivityTestOnly.swift')
            manager=w/'Feather/Utilities/BackgroundTaskManager.swift'
            with manager.open('a') as handle:handle.write((w/'Tests/ActivityApple/NativeProgress.part').read_text())
            device=run(['xcrun','simctl','create','Feather-Activity-Probe-'+os.urandom(4).hex(),'com.apple.CoreSimulator.SimDeviceType.iPhone-17','com.apple.CoreSimulator.SimRuntime.iOS-26-2'],read=True).strip()
            if str(uuid.UUID(device)).lower()!=device.lower():raise SystemExit('Unexpected simulator ID')
            boot=time.monotonic()
            print('ACTIVITY_SIM boot.start',flush=True)
            run(['xcrun','simctl','boot',device],timeout=150)
            run(['xcrun','simctl','bootstatus',device,'-b'],timeout=480)
            print('ACTIVITY_SIM boot.finished wall_seconds='+str(int(time.monotonic()-boot)),flush=True)
            print('ACTIVITY_SIM build.start',flush=True)
            run(['xcodebuild','-quiet','-project','Feather.xcodeproj','-scheme','Feather','-configuration','Release','-destination','platform=iOS Simulator,id='+device,'-derivedDataPath',str(build),'-clonedSourcePackagesDirPath',str(spm),'-onlyUsePackageVersionsFromResolvedFile','ARCHS='+platform.machine(),'ONLY_ACTIVE_ARCH=YES','CODE_SIGN_STYLE=Manual','CODE_SIGN_IDENTITY=-','DEVELOPMENT_TEAM=','build'],cwd=w,timeout=2400)
            print('ACTIVITY_SIM build.finished',flush=True)
            app=build/'Build/Products/Release-iphonesimulator/Feather.app'
            if not (app/'PlugIns/FeatherActivity.appex/FeatherActivity').is_file():raise SystemExit('Missing actual extension')
            if before and hashlib.file_digest(binary.open('rb'),'sha256').hexdigest()==before:
                raise SystemExit('The test-only host was not rebuilt; a cached release cannot satisfy the probe')
            def reset_app(first):
                if not first:
                    # Reset only our own instrumented app on this fresh simulator,
                    # between independent scenarios. No reset during daemon reattach.
                    run(['xcrun','simctl','uninstall',device,'com.raysec.feather'])
                run(['xcrun','simctl','install',device,str(app)],timeout=150)
                return P(run(['xcrun','simctl','get_app_container',device,'com.raysec.feather','data'],read=True).strip())

            def ordinary(container):
                launch(device,'--feather-runtime-activity-probe')
                data=wait_file(container/'Documents/Activity-runtime-result.json',85)
                required=['active-or-stale-only-liveness-policy','observed-request-25-of-200','one-custom-activity-two-jobs','phase-without-fabricated-fraction','same-activity-switched-to-unknown-total','os-ended-with-interrupted-snapshot']
                if data.get('result')=='not-available':raise SystemExit(77)
                if data.get('result')!='passed' or data.get('checks')!=required:
                    raise SystemExit('Runtime ActivityKit did not satisfy the observed-state contract')
                return {**data,'machine':platform.machine()}

            def reconnect(container):
                with loopback_fixture() as url:
                    first=launch(device,'--feather-runtime-reconnect-first',url)
                    begin=wait_file(container/'Documents/Activity-reconnect-started.json',85)
                    if begin.get('result')=='not-available':raise SystemExit(77)
                    if begin.get('result')!='download-and-first-binding-observed':raise SystemExit('Real download/start not observed')
                    time.sleep(.7)
                    second=launch(device,'--feather-runtime-reconnect-second')
                    if second==first:raise SystemExit('No distinct relaunched process')
                    end=wait_file(container/'Documents/Activity-reconnected.json',90)
                    if end.get('result')=='not-available':raise SystemExit(77)
                    if end.get('result')!='passed' or end.get('containsIdentifiers') is not False:
                        raise SystemExit('No verified reattachment')
                    return {'result':'passed','fixture':'bounded slow loopback','evidence':'two distinct processes, original ActivityKit object, matched actual daemon generation, advancing counters and observed cancellation','forceQuitTested':False}

            def continued(container):
                launch(device,'--feather-runtime-grant-probe')
                gr=wait_file(container/'Documents/Activity-continued-result.json',75)
                if gr.get('forcedSystemGrant') is not False or gr.get('physicalBackgroundOrSystemVisualsObserved') is not False:
                    raise SystemExit('Incorrect measurement scope')
                if gr.get('result')=='not-granted-or-unavailable':
                    if gr.get('mode') not in ('requested-not-delivered','finite-only','foreground-only'):raise SystemExit('Unknown fallback evidence')
                    return {'result':'unavailable','executionMode':gr['mode'],'verifiedReadBytes':gr.get('verifiedReadBytes',0)}
                if gr.get('result')!='observed-delivered-grant-and-progress' or gr.get('matchedPublishedCounters') is not True or gr.get('customDuplicate') is not False or gr.get('verifiedReadBytes')!=96*64*1024:
                    raise SystemExit('No verified OS-owned progress for this attempt')
                return {'result':'passed','executionMode':'delivered','verifiedReadBytes':gr['verifiedReadBytes'],'matchedPublishedCounters':True,'duplicateCustomActivityObserved':False}

            phases=[('ordinary',out,ordinary)]
            if relaunch: phases.append(('relaunch',relaunch,reconnect))
            if grant: phases.append(('continued',grant,continued))
            results=[]
            for i,(label,filename,observe) in enumerate(phases):
                try:
                    val=observe(reset_app(first=i==0))
                except SystemExit as e:
                    val={'result':'unavailable' if e.code==77 else 'failed',
                         'classification':'system-capability-unavailable' if e.code==77 else 'observation-incomplete'}
                except (ValueError,OSError,subprocess.SubprocessError) as e:
                    val={'result':'failed','classification':type(e).__name__}
                # Never export raw device/process/task IDs, requests, test account or source paths.
                filename.write_text(json.dumps({**val,'case':label,'source':sha,'testOnly':True,
                    'physicalDevice':False,'systemVisualsInspected':False},indent=2)+'\n')
                results.append(val.get('result'))
                print('isolated ActivityKit case:',label,val.get('result'),flush=True)
            if any(v not in ('passed','unavailable') for v in results):raise SystemExit(1)
            if 'unavailable' in results:raise SystemExit(77)
        finally:
            if device and re.fullmatch(r'[A-Fa-f0-9-]{36}',device):
                subprocess.run(['xcrun','simctl','shutdown',device],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
                subprocess.run(['xcrun','simctl','delete',device],check=True)
if __name__=='__main__':main()
