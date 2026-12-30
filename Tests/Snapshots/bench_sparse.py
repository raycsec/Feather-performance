"""Exercise production CAS on sparse logical GiBs, without filling the device.
Not a physical 12 GiB workload, an Apple signature or a device benchmark."""
import argparse
import json
import os
from pathlib import Path
import resource
import platform
import subprocess
import tempfile
import threading
import time
from test_snapshots import build, call, CAPTURE, VALIDATE, DELETE, new

def allocated(path):
    seen=set(); total=0
    for root, ds, fs in os.walk(path):
        for p in [Path(root),*(Path(root)/n for n in fs)]:
            try:s=p.lstat()
            except FileNotFoundError:continue
            identity=(s.st_dev,s.st_ino)
            if identity not in seen:total+=s.st_blocks*512;seen.add(identity)
    return total
def main():
    parser=argparse.ArgumentParser();parser.add_argument('--gib',type=int,default=12)
    args=parser.parse_args()
    if not 1<=args.gib<=30:parser.error('choose 1..30 GiB')
    n=args.gib*1024**3
    with tempfile.TemporaryDirectory() as t:
        base=Path(t);lib=build(base/'test.so');w=base/'work';w.mkdir();app=w/'Fixture.app';app.mkdir()
        f=app/'OpaqueExecutable';f.touch()
        with f.open('r+b') as out:out.truncate(n)
        assert f.stat().st_blocks*512 < 1024*1024
        done=threading.Event();peak=[0]
        def sample():
            while not done.is_set():
                peak[0]=max(peak[0],allocated(w));done.wait(.025)
        thread=threading.Thread(target=sample);thread.start()
        db=w/'CAS';a,b=new(),new()
        def run(op,id,path=None):
            start=time.monotonic();s=call(lib,op,db,id,path)
            return s,round(time.monotonic()-start,3)
        try:
            first,t1=run(CAPTURE,a,app)
            with f.open('r+b') as out:
                out.write(b'Changed header');out.seek(n-64);out.write(b'Changed tail')
            second,t2=run(CAPTURE,b,app)
            assert second.new_payload_bytes==len(b'Changed headerChanged tail')
            check,t3=run(VALIDATE,b);assert check.seal==second.seal
            stats={'logical_bytes_per_version':n,'first_payload_added':first.new_payload_bytes,
                   'second_payload_added':second.new_payload_bytes,'stored_bytes_added':[first.new_stored_bytes,second.new_stored_bytes],
                   'filesystem_type':subprocess.check_output(['df','-PT',str(w)],text=True).splitlines()[-1].split()[1] if platform.system()=='Linux' else 'unmeasured',
                   'store_device':os.stat(w).st_dev,'filesystem_allocation_unit':os.statvfs(w).f_frsize,
                   'manifest_bytes':[first.manifest_bytes,second.manifest_bytes],
                   'allocated_store_bytes_including_metadata':allocated(db),'source_allocated_bytes':f.stat().st_blocks*512,
                   'peak_sampled_work_tree_allocated_bytes':peak[0],'sample_period_ms':25,
                   'capture_seconds':[t1,t2],'validate_seconds':t3,
                   'process_maxrss_native_units':resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}
            print(json.dumps(stats,indent=2),flush=True)
            run(DELETE,a);check,_=run(VALIDATE,b);assert check.seal==second.seal
        finally:done.set();thread.join()
if __name__=='__main__': main()
