#!/usr/bin/env python3
"""Bounded, opt-in A/B: real HTTP byte ranges from the production virtual ZIP.
Uses synthetic local fixtures, a test-only Python HTTP server and the production
C generation/identity code. Does not measure Vapor/TLS, iOS installation or user data.
"""
import argparse, ctypes as C, errno, hashlib, io, json, os, pathlib, platform
import resource, statistics, subprocess, sys, tempfile, time, zipfile
from test_virtual import BASE, Archive, Server, bind, CANCEL
ROOT=BASE/"Feather/Utilities/ExternalAppTree"
TINY_REQUESTS=8
def check(cmd): return subprocess.check_output(cmd)
def compile_lib(root,which,rev):
    c=root/f'{which}.c'
    if which=='baseline':
        c.write_bytes(check(['git','-C',BASE,'show',f'{rev}:Feather/Utilities/ExternalAppTree/FeatherExternalAppTree.c']))
    else:c.write_bytes((ROOT/'FeatherExternalAppTree.c').read_bytes())
    so=root/f'{which}.so'
    subprocess.run(['cc','-std=c11','-O2','-Wall','-Wextra','-Werror','-fPIC','-shared',
                    '-I',ROOT,c,BASE/'Feather/Backend/Server/VirtualStore.c', BASE/'Tests/VirtualOTA/pread_fault.c',
                    '-Wl,--wrap=pread','-Wl,--wrap=pread64','-pthread','-lz','-lcrypto','-o',so],check=True)
    return so
def fixture(root):
    app=root/'Measured.app';app.mkdir();(app/'Info.plist').write_bytes(b'<plist><dict/></plist>')
    leaf=app
    for i in range(10):leaf=leaf/f'd{i}';leaf.mkdir()
    for i in range(512):
        (leaf/f'r{i:03d}').write_bytes(hashlib.shake_256(str(i).encode()).digest(1024))
    (app/'Large').write_bytes(hashlib.shake_256(b'owned').digest(4<<20))
    return app,leaf
def timed(call):
    t=time.perf_counter();c=time.process_time();v=call()
    return time.perf_counter()-t,time.process_time()-c,v
def sample(so,app):
    lib=bind(so)
    with Archive(lib,app) as a:
        assert a.rc==0
        with Server(a) as server:
            def ranges():
                h=hashlib.sha256()
                for i in range(TINY_REQUESTS):
                    code,headers,data=server.call(r=f'bytes={a.size-100-i}-{a.size-69-i}')
                    assert code==206 and len(data)==32 and int(headers['Content-Length'])==len(data)
                    h.update(data)
                return h.hexdigest()
            wt,pc,rh=timed(ranges)
            wt2,pc2,resp=timed(server.call);assert resp[0]==200
            whole=resp[2];assert len(whole)==a.size
            with zipfile.ZipFile(io.BytesIO(whole)) as z:
                assert z.testzip() is None and len(z.infolist())==525
            return dict(ranges_s=wt,ranges_cpu_s=pc,full_s=wt2,full_cpu_s=pc2,
                        peak_rss_kib=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                        size=a.size,sha=hashlib.sha256(whole).hexdigest(),ranges_sha=rh)
def init_tree(lib,app):
    v=C.c_void_p();assert lib.fe_app_tree_open(os.fsencode(app), C.byref(v),None,None)==0
    lib.fe_app_tree_validate.argtypes=[C.c_void_p,C.c_void_p,C.c_void_p];lib.fe_app_tree_validate.restype=C.c_int
    return v
def regress(so,app,leaf):
    lib=bind(so);v=init_tree(lib,app)
    try:
        # libffi may allocate its first callback trampoline lazily. Warm it
        # before taking the process FD baseline (not inside a validation).
        @CANCEL
        def warm(_):return 1
        assert lib.fe_app_tree_validate(v,warm,None)==errno.ECANCELED
        handles=len(os.listdir('/proc/self/fd'))
        for _ in range(8):
            visits=[0]
            @CANCEL
            def stop(_):visits[0]+=1;return int(visits[0]==25)
            assert lib.fe_app_tree_validate(v,stop,None)==errno.ECANCELED
        assert len(os.listdir('/proc/self/fd'))==handles
        # Constrain this test process, not the host. The alternative low-FD path
        # is needed for deep trees when there are only a few free descriptors.
        soft,hard=resource.getrlimit(resource.RLIMIT_NOFILE)
        try:
            resource.setrlimit(resource.RLIMIT_NOFILE,(min(soft,handles+4),hard))
            assert lib.fe_app_tree_validate(v,None,None)==0
        finally:resource.setrlimit(resource.RLIMIT_NOFILE,(soft,hard))
        assert len(os.listdir('/proc/self/fd'))==handles
        # A normal file provider move/cancellation mid-traversal must not pass
        # just because a formerly selected directory descriptor is still open.
        visits=[0]
        @CANCEL
        def move(_):
            visits[0]+=1
            if visits[0]==30:leaf.rename(leaf.with_name('moved-by-owner'))
            return 0
        assert lib.fe_app_tree_validate(v,move,None) not in (0,errno.ECANCELED)
        assert len(os.listdir('/proc/self/fd'))==handles
    finally:lib.fe_app_tree_close(v)
def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--regress-only',action='store_true',help='Only the cancellation/movement/FD-limit checks, no A/B or git history required')
    ap.add_argument('--base',default='6973c1e');ap.add_argument('--out',type=pathlib.Path)
    ap.add_argument('--child',nargs=2);args=ap.parse_args()
    if args.child:print(json.dumps(sample(*map(pathlib.Path,args.child))));return
    if sys.platform!='linux':raise SystemExit('Host regression/benchmark uses Linux FD counts and linker wrappers')
    if args.out and args.out.exists():raise SystemExit('Not replacing an existing result')
    with tempfile.TemporaryDirectory(prefix='feather-owned-range-') as name:
        root=pathlib.Path(name);app,leaf=fixture(root)
        if args.regress_only:
            regress(compile_lib(root,'candidate',args.base),app,leaf)
            print('PASS: deep-tree generation on cancellation, FD scarcity and normal source move')
            return
        libs={k:compile_lib(root,k,args.base) for k in ('baseline','candidate')}
        source_hash=hashlib.sha256((ROOT/'FeatherExternalAppTree.c').read_bytes()).hexdigest()
        def run(k):
            return json.loads(check([sys.executable,'-B',__file__,'--child',libs[k],app]))
        for k in libs:run(k) # both variants see warm fixtures
        rows=[];identity=None
        for i in range(8):
            for k in (('candidate','baseline') if i%2 else ('baseline','candidate')):
                v=run(k); ids=(v['sha'],v['ranges_sha'])
                if identity is None:identity=ids
                assert ids==identity
                rows.append(dict(pair=i,kind=k,**v))
        regress(libs['candidate'],app,leaf)
    summary={}
    for k in libs:
        by=[r for r in rows if r['kind']==k]
        summary[k]={x:statistics.median(r[x] for r in by) for x in ('ranges_s','ranges_cpu_s','full_s','full_cpu_s','peak_rss_kib')}
        summary[k]['range_requests_per_s']=TINY_REQUESTS/summary[k]['ranges_s']
        summary[k]['full_mib_per_s']=by[0]['size']/2**20/summary[k]['full_s']
    result=dict(scope='Fully checked local HTTP GET using production C and test-only HTTP, warm synthetic 512 small files at depth ten + 4MiB; no Vapor/TLS/physical device',host=platform.platform(),baseline=check(['git','-C',BASE,'rev-parse',args.base]).decode().strip(),
                production_tree_source_sha256=source_hash,range_requests_per_trial=TINY_REQUESTS,summary=summary,rows=rows)
    if args.out:args.out.write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(dict(size=rows[0]['size'],sha=rows[0]['sha'],summary=summary)))
if __name__=='__main__':main()
