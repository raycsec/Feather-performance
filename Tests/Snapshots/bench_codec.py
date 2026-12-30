"""Real store A/B over identical generated content. No user archive, no emulated CPU speed."""
import ctypes as C
import json
from pathlib import Path
import random
import statistics
import tempfile
import time
from test_snapshots import BLOCK, Stats, P, build, call, new, VALIDATE
from bench_sparse import allocated

def main():
    rng=random.Random(2103)
    with tempfile.TemporaryDirectory() as t:
        root=Path(t);lib=build(root/'snap.so');app=root/'Example.app';app.mkdir()
        table=bytes(65+i%16 for i in range(256))
        for i in range(24):
            b=rng.randbytes(BLOCK)
            (app/str(i)).write_bytes(b.translate(table) if i%2 else b)
        api=lib.fs_snapshot_capture_policy;api.argtypes=[C.c_char_p,C.c_char_p,C.c_char_p,C.c_int,P,P,P,C.POINTER(Stats)]
        groups={'raw':[],'compact':[]}
        for trial,allow in enumerate((0,2,2,0,2,0)):
            store=root/f'store{trial}';v=new();s=Stats();t0=time.monotonic()
            assert api(bytes(store),v.encode(),bytes(app),allow,None,None,None,C.byref(s))==0
            t1=time.monotonic();assert call(lib,VALIDATE,store,v).seal==s.seal;t2=time.monotonic()
            # Identical second capture must add exactly zero representation bytes.
            again=Stats();assert api(bytes(store),new().encode(),bytes(app),allow,None,None,None,C.byref(again))==0
            assert again.new_payload_bytes==again.new_stored_bytes==0
            groups['compact' if allow else 'raw'].append({'capture_s':round(t1-t0,4),'validate_s':round(t2-t1,4),
                'logical_added':s.new_payload_bytes,'stored_added':s.new_stored_bytes,'store_allocated_with_two_versions':allocated(store)})
        print(json.dumps({'fixture':'24 unique 1 MiB objects; half high entropy, half 16-symbol synthetic text; same bytes all trials',
            'measurements':groups,'medians':{k:{f:statistics.median(r[f] for r in v) for f in v[0]} for k,v in groups.items()}},indent=2))
if __name__=='__main__':main()
