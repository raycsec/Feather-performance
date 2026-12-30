"""Test the production C++ reader/plist generator without a certificate, binary signature or device."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import random
import resource
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("probe")
parser.add_argument("old")
parser.add_argument("--large", action="store_true", help="read >4 GiB under a 256 MiB address-space limit on Linux")
parser.add_argument("--sizes", nargs="+", type=int, help="additional logical byte counts for sparse fixture tests")
args = parser.parse_args()


def limit():
    resource.setrlimit(resource.RLIMIT_AS, (256 << 20, 256 << 20))


def run(mode, path, expect=0, baseline=False, capped=False):
    r = subprocess.run([args.old if baseline else args.probe, mode, path], capture_output=True, timeout=600,
                       preexec_fn=limit if capped and sys.platform.startswith("linux") else None)
    assert r.returncode == expect, (mode, path.name, r.returncode, r.stderr.decode(errors="replace"))
    return r


def digests(path):
    a, b = hashlib.sha1(), hashlib.sha256()
    with path.open("rb") as f:
        while chunk := f.read(1 << 20):
            a.update(chunk)
            b.update(chunk)
    return a.digest(), b.digest()


def check_hash(path, cap=False, old=False, sums=False):
    expected = digests(path)
    if sums and shutil.which("sha1sum") and shutil.which("sha256sum"):
        for algo, digest in zip(("sha1sum", "sha256sum"), expected):
            assert subprocess.check_output([algo, path]).split(maxsplit=1)[0].decode() == digest.hex()
    def sample(baseline):
        a, b, n, blocks, seconds, rss = run("hash", path, capped=cap, baseline=baseline).stdout.decode().split()
        assert bytes.fromhex(a) == expected[0] and bytes.fromhex(b) == expected[1]
        size = path.stat().st_size
        if not baseline:
            assert int(n) == size and int(blocks) == (size + 65535) // 65536
        return {"logical_bytes": size, "read_seconds": float(seconds), "process_peak_rss_kib": int(rss),
                "reader": "pinned-mmap" if baseline else "bounded", "sample_mib_s": round(size / (1 << 20) / float(seconds), 2)}
    if old: print(json.dumps(sample(True)), flush=True)
    result = sample(False)
    if old or cap: print(json.dumps(result), flush=True)
    return result


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    app = root / "Own.app"
    app.mkdir()
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Own", "CFBundleIdentifier": "test.own"}))
    (app / "Own").write_bytes(b"not an executable")
    (app / "_CodeSignature").mkdir()
    (app / "_CodeSignature/CodeResources").write_bytes(b"existing envelope")
    for name, data in {"fr.lproj/value.strings": b"sample", "fr.lproj/locversion.plist": b"ignored",
                       "empty": b"", ".DS_Store": b"A", "nested/r": bytes(range(256)) * 1281}.items():
        p = app / name
        p.parent.mkdir(exist_ok=True)
        p.write_bytes(data)

    r = run("manifest", app)
    assert r.stdout == run("manifest", app, baseline=True).stdout == run("nested", app).stdout
    root_bytes = sum(p.stat().st_size for p in app.rglob("*") if p.is_file() and p.name not in ("CodeResources", "Own"))
    assert r.stderr.decode().strip() == f"root-bytes {root_bytes}"
    resources = plistlib.loads(r.stdout)
    for name in ("empty", "nested/r", "fr.lproj/value.strings"):
        expected = digests(app / name)
        assert resources["files2"][name]["hash"] == expected[0] and resources["files2"][name]["hash2"] == expected[1]
        check_hash(app / name, sums=True)
        assert run("base64", app / name).stdout.split()[:2] == [base64.b64encode(x) for x in expected]
    run("cancelManifest", app, 1)
    # The resolver must not silently hash the executable as an ordinary
    # resource if the mandatory metadata is missing or cannot be parsed.
    info = app / "Info.plist"
    original = info.read_bytes()
    info.unlink()
    run("manifest", app, 1)
    info.write_bytes(b"not a plist")
    run("manifest", app, 1)
    info.write_bytes(plistlib.dumps({}))
    run("manifest", app, 1)
    info.write_bytes(original)
    missing = app / "missing"
    for p in (app, missing):
        run("hash", p, 1)
        run("base64", p, 1)
    fifo = root / "fifo"
    os.mkfifo(fifo)
    run("hash", fifo, 1)
    proc_mem = Path("/proc/self/mem")
    if proc_mem.exists(): run("hash", proc_mem, 1)  # real read EIO, not an empty file
    mutable = root / "mutable"
    mutable.write_bytes(bytes(1 << 20))
    run("cancel", mutable, 1)
    run("truncate", mutable, 1)
    bad = app / "dangling"
    bad.symlink_to(missing)
    run("manifest", app, 1)
    run("nested", app, 1)  # failure must propagate also with no denominator/stat pass
    bad.unlink()
    if os.geteuid() != 0:
        locked = app / "locked"
        locked.mkdir(mode=0o000)
        try: run("manifest", app, 1)
        finally: locked.chmod(0o700)
    print("PASS: byte-identical pinned CodeResources, SHA/base64, exact root phase; errors/cancel do not become empty success.", flush=True)

    medium = root / "dense"
    rng = random.Random(1021)
    with medium.open("wb") as f:
        for _ in range(64): f.write(rng.randbytes(1 << 20))
    check_hash(medium, old=True)
    for size in ([2**32 + 12345] if args.large else []) + (args.sizes or []):
        assert size >= 128
        p = root / "sparse"
        with p.open("wb") as f:
            for offset in [0, size // 2, size - 40]:
                f.seek(offset); f.write(bytes(range(40)))
        check_hash(p, cap=True, sums=(size == 2**32 + 12345))
        if size == 2**32 + 12345:
            resource_path = app / "large"
            os.link(p, resource_path)
            measured = run("largeManifest", app, capped=True)
            assert measured.stderr.decode().splitlines()[-1] == f"root-bytes {root_bytes + size}"
            assert len(plistlib.loads(measured.stdout)["files2"]["large"]["hash2"]) == 32
            print("PASS: >4 GiB main-bundle manifest:", "; ".join(measured.stderr.decode().splitlines()), flush=True)
            resource_path.unlink()
        p.unlink()
