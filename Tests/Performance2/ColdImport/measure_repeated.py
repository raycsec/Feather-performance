"""Narrow workload: dense repeated 1 MiB pages in an owned directory.
Measures synchronous native snapshot capture (NOT .app install, ZIP, or UI).
Use alongside the mixed cold-import protocol, never as a substitute for it.
"""
import argparse
import ctypes as C
import hashlib
import json
import os
from pathlib import Path
import platform
import random
import shutil
import statistics
import subprocess as sp
import sys
import tempfile
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Snapshots"))
from test_snapshots import call, lib_at, CAPTURE, VALIDATE, RESTORE

def fingerprint(p):
    h=hashlib.sha256()
    with p.open("rb") as f:
        for buf in iter(lambda:f.read(1<<20),b""):
            h.update(buf)
    return h.hexdigest()

def main():
    parser=argparse.ArgumentParser()
    for option in ("baseline","candidate","work","out"):
        parser.add_argument("--"+option,type=Path,required=True)
    parser.add_argument("--pairs",default=8,type=int,choices=range(1,17))
    args=parser.parse_args()
    if shutil.disk_usage(args.work).free < 800*(1<<20):
        raise RuntimeError("Requires 800 MiB available space")
    profiles={};trials=[]
    with tempfile.TemporaryDirectory(dir=args.work) as tmp:
        temp=Path(tmp);libs={}
        for key in ("baseline","candidate"):
            root=getattr(args,key).resolve()
            if sp.check_output(["git","-C",root,"status","--porcelain","-uno"]):
                raise RuntimeError("Benchmark only clean tracked sources")
            source=root/"Feather/Backend/Snapshots/FeatherSnapshot.c"
            binary=temp/(key+".so");apple=platform.system()=="Darwin"
            sp.run([os.getenv("CC","cc"),"-O2","-Wall","-Wextra","-Werror",
                    "-dynamiclib" if apple else "-shared","-fPIC",source,"-lz","-o",binary,
                    *([] if apple else ["-lcrypto"])],check=True)
            profiles[key]={"commit":sp.check_output(["git","-C",root,"rev-parse","HEAD"],text=True).strip(),
                           "binary_sha256":fingerprint(binary)}
            libs[key]=lib_at(binary)
        app=temp/"Owned.app";app.mkdir()
        payload=app/"repeated.bin";block=random.Random(931073).randbytes(1<<20);count=128
        with payload.open("wb") as f:
            for _ in range(count): f.write(block)
        payload.chmod(0o444);initial_hash=fingerprint(payload)
        for pair in range(args.pairs):
            for arm in (("baseline","candidate") if pair%2==0 else ("candidate","baseline")):
                with tempfile.TemporaryDirectory(dir=temp) as run:
                    store=Path(run)/"cas";ver=str(uuid.uuid4());tic=time.perf_counter();cpu=time.process_time()
                    stat=call(libs[arm],CAPTURE,store,ver,app)
                    dt=time.perf_counter()-tic;dc=time.process_time()-cpu
                    assert stat.logical_bytes==count*len(block) and stat.new_payload_bytes==len(block)
                    assert call(libs[arm],VALIDATE,store,ver).seal==stat.seal
                    dest=Path(run)/"out";dest.mkdir();call(libs[arm],RESTORE,store,ver,dest)
                    assert fingerprint(dest/app.name/payload.name)==initial_hash
                    trials.append(dict(pair=pair+1,arm=arm,wall_s=dt,cpu_s=dc,
                                       new_stored_bytes=stat.new_stored_bytes,logical_bytes=stat.logical_bytes))
        assert fingerprint(payload)==initial_hash
        med={arm:{k:statistics.median(r[k] for r in trials if r["arm"]==arm)
                  for k in ("wall_s","cpu_s","new_stored_bytes")} for arm in libs}
        data=dict(revisions=profiles,fixture="128 identical dense pseudorandom 1-MiB blocks, regular readonly source",
                  host=platform.platform(),source_file_bytes=payload.stat().st_size,
                  source_file_allocated=payload.stat().st_blocks*512,source_sha256=initial_hash,
                  thread="single native writer; validation, full restore and independent SHA outside timers",
                  pairs=args.pairs,rounds=trials,median=med)
        args.out.write_text(json.dumps(data,indent=2)+"\n")
        print(json.dumps(med))
if __name__=="__main__":main()
