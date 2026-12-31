#!/usr/bin/env python3
"""Dense local component benchmark. No application input, credentials, or sign/install activity."""
import ctypes as C, hashlib, json, os, platform, stat, struct, sys, tempfile, threading, time, zipfile
from pathlib import Path
here=Path(__file__).resolve().parent; root=here.parents[1]
sys.path[:0]=[str(root/'Tests/P3DirectoryReview'),str(root/'Tests/Snapshots')]
from fixture import generate, freeze
from test_direct_package import DirectPackage
from test_external_app_capture import ExternalCapture
from test_snapshots import Stats, new, P

def evidence(app):
    facts={}
    for path in sorted([app,*app.rglob('*')]):
        s=path.lstat()
        digest=None
        if path.is_file():
            with path.open('rb') as f:digest=hashlib.file_digest(f,'sha256').hexdigest()
        facts[str(path.relative_to(app))]=(s.st_dev,s.st_ino,s.st_nlink,s.st_mode,s.st_size,s.st_mtime_ns,s.st_ctime_ns,digest)
    return facts

def space(base):
    seen=set(); total=logical=0
    for path in [base,*base.rglob('*')]:
        try:s=path.lstat()
        except FileNotFoundError:continue
        k=(s.st_dev,s.st_ino)
        if k in seen:continue
        seen.add(k);total+=s.st_blocks*512
        if stat.S_ISREG(s.st_mode):logical+=s.st_size
    return total,logical

def measured(base,fn):
    stopped=threading.Event();peak=[0,0]
    def check():
        try:
            for i,value in enumerate(space(base)):peak[i]=max(peak[i],value)
        except OSError: pass # retired private transaction path
    def watch():
        while not stopped.wait(.005):check()
    worker=threading.Thread(target=watch);worker.start(); start=time.monotonic()
    try:result=fn()
    finally:elapsed=time.monotonic()-start; stopped.set();worker.join();check()
    a,l=space(base)
    return result,dict(seconds=round(elapsed,5),sampledPeakAllocatedBytes=peak[0],sampledPeakRegularLogicalBytes=peak[1],
                       finalAllocatedBytes=a,finalRegularLogicalBytes=l)

def run():
    assert os.environ.get('MINIZIP_DIR'), 'Set MINIZIP_DIR to local, pinned Zip/minizip'
    DirectPackage.setUpClass(); ExternalCapture.setUpClass()
    native=DirectPackage.lib; cas=ExternalCapture.lib; rows=[]
    try:
      with tempfile.TemporaryDirectory() as wk:
        w=Path(wk); app=generate(w/'input')
        # Own synthetic header shape; no entry point, profile, CMS or runnable app.
        for e in ['Fixture','PlugIns/Deep.appex/Extension','Watch/Nested.app/Nested','Frameworks/Foo.framework/Foo','PlugIns/Deep.appex/Frameworks/Bar.framework/Bar']:
            (app/e).write_bytes(struct.pack('<8I6I',0xfeedfacf,0x0100000c,0,6 if 'framework/' in e else 2,1,24,0,0,
                                           0x2c,24,56,0,0,0))
        for j in range(3):
            with (app/'Resources'/f'Dense-{j}.bin').open('xb') as out:
                for n in range(32): # repeat the first 32 MiB once; third file is unique
                    out.write(hashlib.shake_256(f'Feather own dense probe/{1 if j==2 else 0}/{n}'.encode()).digest(1<<20))
        freeze(app)
        before=evidence(app);srcAlloc,srcLogical=space(app)
        for idx in range(3):
            sample={}; out=w/f'ipa-{idx}';out.mkdir(mode=0o700);store=w/f'cas-{idx}'
            def pin(lib):
                handle=P();start=time.monotonic()
                assert lib.fe_app_tree_open(os.fsencode(app),C.byref(handle),None,None)==0
                return handle,round(time.monotonic()-start,5)
            t,sample['scanSeconds']=pin(native)
            try:
                rc,sample['directIPA']=measured(out,lambda:native.fe_run_package(t,os.fsencode(app.name),os.fsencode(out),64<<20,1,None,None,None))
                assert rc==0
            finally:native.fe_app_tree_close(t)
            with zipfile.ZipFile(out/'Package.ipa') as archive:
                names={m.filename for m in archive.infolist() if not m.is_dir()}
                prefix='Payload/'+app.name+'/'
                assert names=={prefix+k for k,x in before.items() if x[-1] is not None}
                start=time.monotonic()
                for m in names:
                    with archive.open(m) as f:assert hashlib.file_digest(f,'sha256').hexdigest()==before[m[len(prefix):]][-1]
                sample['readbackSeconds']=round(time.monotonic()-start,5)
            (out/'Package.ipa').unlink()
            assert not list(out.iterdir()); sample['directIPAFilesAfterRelease']=0
            t,_=pin(cas)
            try:
                def capture():
                    s=Stats();rc=cas.fs_snapshot_capture_external(os.fsencode(store),new().encode(),t,1,None,None,None,C.byref(s))
                    assert rc==0 and s.logical_bytes==srcLogical
                    return s
                for name in ('coldCAS','repeatCAS'):
                    s,m=measured(store,capture);m['newStoredBytes']=s.new_stored_bytes;sample[name]=m
                assert sample['repeatCAS']['newStoredBytes']==0
            finally:cas.fe_app_tree_close(t)
            assert before==evidence(app);rows.append(sample)
        return {'platform':platform.system()+' '+platform.machine(),'sourceLogicalBytes':srcLogical,'sourceAllocatedBytes':srcAlloc,
                'fixture':'Synthetic dense 96 MiB resources (32 MiB deliberate duplicate) plus nested headers; source frozen.',
                'sourceHashesAndMetadataUnchanged':True,'sampling':'5ms st_blocks*512, inode-dedup; includes parent dirs; not physical-exclusive/reflink measurement',
                'measures':'Only C directory reader, snapshot CAS and ZIP64 writer/readback; no provider, SwiftUI, actual signing or system installation.',
                'runs':rows}
    finally:DirectPackage.tearDownClass();ExternalCapture.doClassCleanups()
if __name__=='__main__':print(json.dumps(run(),indent=2))
