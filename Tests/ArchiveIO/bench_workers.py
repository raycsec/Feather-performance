#!/usr/bin/env python3
"""Fresh-process runs of production pinned staging extraction, never a Python emulation.
Usage: python3 bench_workers.py /absolute/path/to/native-runner /path/to/scratch > report.json
"""
import hashlib, json, os, pathlib, platform, random, shutil, statistics, subprocess, sys, tempfile, time, zipfile
runner, scratch = [pathlib.Path(p).resolve() for p in sys.argv[1:]]
root = "Payload/Bench.app/"
def sha(path):
    with path.open("rb") as f:
        h = hashlib.sha256()
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
        return h.hexdigest()
def build(path, sizes):
    expected, rng = {}, random.Random(4118)
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=3) as z:
        z.writestr(root+"Info.plist", b"fixture")
        expected[root+"Info.plist"] = hashlib.sha256(b"fixture").hexdigest()
        for i, n in enumerate(sizes):
            unit = rng.randbytes(n if i%3 == 0 else min(n, 8192 if i%3 == 1 else 256))
            data = (unit * ((n+len(unit)-1)//len(unit)))[:n]
            key = f"{root}r{i%19}/asset-{i}"
            z.writestr(key, data); expected[key] = hashlib.sha256(data).hexdigest()
    return expected
def verify(tree, expected):
    got = {str(p.relative_to(tree)):sha(p) for p in tree.rglob("*") if p.is_file()}
    assert got == expected
    return 512 * (tree.stat().st_blocks+sum(p.stat().st_blocks for p in tree.rglob("*")))
out = {"platform":platform.platform(),"machine":platform.machine(),
       "allowed_cpus":len(os.sched_getaffinity(0)) if hasattr(os,"sched_getaffinity") else os.cpu_count(),
       "method":"4 rotated rounds on warm shared filesystem; wall includes exec, excludes verification and cleanup. Image RSS is VmHWM on Linux; allocated output is final st_blocks incl dirs, not peak device traffic.",
       "profiles":{}}
with tempfile.TemporaryDirectory(dir=scratch) as t:
    tmp = pathlib.Path(t)
    for name, sizes in {"smalls":[16<<10]*3072, "larges":[12<<20]*8,
                        "mixed":([4<<10]*28+[256<<10]*3+[8<<20])*12}.items():
        ipa = tmp/(name+".ipa"); expected = build(ipa,sizes)
        source_hash=sha(ipa)
        profile = {"members":len(expected), "logical_bytes":sum(sizes)+7, "zip_bytes":ipa.stat().st_size,
                   "repeat":[], "median":{}}
        widths=[1,2,4,6]
        for rotation in range(4):
            for width in widths[rotation:]+widths[:rotation]:
                target=tmp/"staged";target.mkdir()
                tic=time.monotonic()
                raw=subprocess.check_output([runner,"extract-pinned",ipa,target],text=True,
                    env={**os.environ,"FEATHER_TEST_WORKERS":str(width)})
                wall=time.monotonic()-tic; r=json.loads(raw)
                assert r["progress_valid"] and r["result"]==0 and r["done"]==r["total"]==profile["logical_bytes"]
                actual = min(width,4) if sum(n>=256<<10 for n in sizes)*4<len(expected) else width
                assert r["workers"]==actual and sum(r["worker_bytes"])==r["done"] and all(r["worker_bytes"])
                space=verify(target,expected);shutil.rmtree(target)
                profile["repeat"].append({"requested":width, "width":actual, "wall_s":round(wall,6), "cpu_s":r["cpu_seconds"],
                    "rss_image_kib":r["image_peak_kib"], "output_allocated_bytes":space, "worker_bytes":r["worker_bytes"]})
        assert sha(ipa)==source_hash
        for width in widths:
            samples=[s for s in profile["repeat"] if s["requested"]==width]
            row={k:round(statistics.median(s[k] for s in samples),6) for k in
                 ("wall_s","cpu_s","rss_image_kib","output_allocated_bytes")}
            row["actual_workers"]=samples[0]["width"]
            row["logical_mib_s"]=round(profile["logical_bytes"]/(1<<20)/row["wall_s"],2)
            profile["median"][width]=row
        out["profiles"][name]=profile
        print(name,profile["median"],file=sys.stderr,flush=True)
print(json.dumps(out,indent=2))
