#!/usr/bin/env python3
"""Measure the real native writer on generated PNG/text. No network, real IPAs or keys."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import random
import shutil
import statistics
import struct
import subprocess
import tempfile
import time
import zipfile
import zlib


def sha(b):
    return hashlib.sha256(b).hexdigest()


def png(seed):
    rng = random.Random(seed)
    def chunk(t, b):
        return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t+b))
    raw = b"".join(b"\0" + rng.randbytes(512 * 3) for _ in range(512))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 512, 512, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def fixture(app, disguise=False):
    app.mkdir()
    (app/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"org.example.bench",
                                                  "CFBundleExecutable":"Fake"}))
    (app/"Fake").write_bytes(b"layout fixture only, not executable code\n")
    (app/"Fake").chmod(0o755)
    for i in range(12):
        (app/(f"tile-{i}.opaque" if disguise else f"tile-{i}.png")).write_bytes(png(42+i))
        with (app/(f"records-{i}.png" if disguise else f"records-{i}.jsonl")).open("wb") as f:
            for j in range(12000):
                f.write(('{"tile":%d,"row":%d,"label":"measured fixture","a":%d,"b":%d}\n'
                         % (i, j, j % 512, (17*j+i) % 997)).encode())
    return {"Payload/"+app.name+"/"+f.name:sha(f.read_bytes()) for f in app.iterdir()}


def allocated(folder):
    # Do not double-count the writer's publication hard link.
    files = {}
    for p in folder.iterdir():
        try:
            st = p.stat()
        except FileNotFoundError:
            continue
        files[st.st_dev, st.st_ino] = st.st_blocks * 512
    return sum(files.values())


def build(repo, dep, temp, experimental, cas):
    for row in (repo/"Tests/ArchiveIO/minizip.sha256").read_text().splitlines():
        digest, filename = row.split("  ", 1)
        if sha((dep/filename).read_bytes()) != digest:
            raise ValueError("unexpected MiniZip source: "+filename)
    src = repo/"Feather/Utilities/ArchiveIO"
    c = src/"FeatherArchiveIO.c"
    cc = [os.getenv("CC","cc"), "-std=gnu11", "-O2"]
    objs = []
    for unit in ("ioapi", "zip", "unzip"):
        obj = temp/(unit+".o")
        subprocess.run(cc+["-I", dep/"include", "-c", dep/(unit+".c"), "-o",obj],check=True)
        objs.append(obj)
    if cas:
        store = repo/"Feather/Backend/Snapshots"
        runner = temp/"cas-native"
        subprocess.run(cc+["-I",src,"-I",store,src/"FARStreamWriter.c",store/"FeatherSnapshot.c",
                           Path(__file__).with_name("cas_runner.c"), *objs,"-pthread","-lz",
                           *([] if platform.system()=="Darwin" else ["-lcrypto"]),"-o",runner],check=True)
        return runner, runner
    def link(c, name):
        runner = temp/name
        subprocess.run(cc+["-I", src, c, repo/"Tests/ArchiveIO/runner.c", *objs, "-pthread","-lz","-o", runner],check=True)
        return runner
    native = link(c, "native")
    if not experimental:
        return native, native
    # Controlled A/B only: we generated these 12 genuine PNGs. Never apply this filename
    # test to untrusted product material or silently rewrite a changed writer.
    old = "int method = isDir || isLink || w->compression == 0 ? 0 : Z_DEFLATED;"
    new = 'int method = isDir || isLink || w->compression == 0 || (length > 4 && !strcmp(entry+length-4,".png")) ? 0 : Z_DEFLATED;'
    code = c.read_text()
    if code.count(old) != 1:
        raise ValueError("baseline changed: specify the documented baseline tree, or --adaptive-value for a tested product policy")
    ab = temp/"ab-only.c"
    ab.write_text(code.replace(old, new))
    return native, link(ab, "ab-only")


def run(runner, app, outdir, level, name, expected):
    dest = outdir/"result.ipa"
    start = time.perf_counter()
    child = subprocess.Popen([runner,"write",app,dest,str(level)], stdout=subprocess.PIPE, text=True)
    peak = 0
    while child.poll() is None:
        peak = max(peak, allocated(outdir))
        time.sleep(0.005)
    wall = time.perf_counter() - start
    data = json.loads(child.communicate()[0])
    if child.returncode or data["result"] != 0 or not data["progress_valid"]:
        raise ValueError(data)
    with zipfile.ZipFile(dest) as a:
        members = [m for m in a.infolist() if not m.is_dir()]
        if len(members) != len(expected) or {m.filename for m in members} != set(expected):
            raise ValueError("member set changed")
        for m in members:
            method = 0 if name == "store" or (name in {"known-png-store+fast","adaptive"} and Path(m.filename).name.startswith("tile-")) else 8
            if sha(a.read(m)) != expected[m.filename] or m.compress_type != method:
                raise ValueError((m.filename, m.compress_type, method))
    persistent = allocated(outdir)
    row = dict(wall_seconds=wall, cpu_seconds=data["cpu_seconds"], image_peak_kib=data["image_peak_kib"],
               ipa_bytes=dest.stat().st_size, persistent_allocated=persistent,
               peak_sampled_output_allocated=max(peak,persistent))
    dest.unlink()
    return row


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--source-root", type=Path, default=Path(__file__).resolve().parents[2])
    ap.add_argument("--minizip", type=Path, required=True, help="Zip 2.1.2 /Zip/minizip, verified against manifest")
    ap.add_argument("--cas", action="store_true", help="measure real leased snapshot-to-IPA export; capture once before timing")
    ap.add_argument("--disguise-extensions", action="store_true", help="give real PNGs .opaque and plain JSONL .png; intended for native Adaptive only")
    ap.add_argument("--repetitions", type=int, default=3)
    ap.add_argument("--work-parent", type=Path)
    policy = ap.add_mutually_exclusive_group()
    policy.add_argument("--adaptive-value",type=int, default=-2, help="production Adaptive value (default: -2)")
    policy.add_argument("--baseline-experiment",action="store_true", help="use historical pre-Adaptive writer; controlled prototype on known test files only")
    args = ap.parse_args()
    if args.cas and args.baseline_experiment:
        ap.error("literal baseline only available for directory writer")
    if args.disguise_extensions and args.baseline_experiment:
        ap.error("misleading extension test is for production Adaptive only")
    if args.repetitions <= 0:
        ap.error("positive repetitions required")
    repo = args.source_root.resolve()
    with tempfile.TemporaryDirectory(prefix="feather-export-bench-",dir=args.work_parent) as t:
        t = Path(t).resolve()
        if shutil.disk_usage(t).free < 150 * 2**20:
            raise ValueError("at least 150 MiB free required")
        native, variant = build(repo,args.minizip.resolve(),t,args.baseline_experiment,args.cas)
        app, out = t/"Fixture.app", t/"out"
        out.mkdir()
        expected = fixture(app, args.disguise_extensions)
        input_for_export = app
        if args.cas:
            input_for_export = t/"cas"
            subprocess.run([native,"capture",input_for_export,app],check=True)
        strategies = [("store",native,0),("fast",native,1),("default",native,-1),("best",native,9)]
        strategies.append(("known-png-store+fast",variant,1) if args.baseline_experiment else ("adaptive",native,args.adaptive_value))
        rows = {k:[] for k,_,_ in strategies}
        for n in range(args.repetitions):
            i = (2*n) % len(strategies)
            for k,runner,level in strategies[i:]+strategies[:i]:
                rows[k].append(run(runner,input_for_export,out,level,k,expected))
        print(json.dumps(dict(platform=platform.platform(), source_sha256=sha((repo/"Feather/Utilities/ArchiveIO"/("FARStreamWriter.c" if args.cas else "FeatherArchiveIO.c")).read_bytes()),
                              backend="snapshot" if args.cas else "directory",
                              input_bytes=sum(p.stat().st_size for p in app.iterdir()),input_allocated=allocated(app),
                              png_bytes=sum(p.stat().st_size for p in app.glob("tile-*")), verified_files=len(expected),
                              disguised_extensions=args.disguise_extensions, adaptive_value=None if args.baseline_experiment else args.adaptive_value,
                              medians={k:{m:statistics.median(v[m] for v in rr) for m in rr[0]} for k,rr in rows.items()},
                              repetitions=rows),indent=2))


if __name__ == "__main__":
    main()
