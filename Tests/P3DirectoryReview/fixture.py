#!/usr/bin/env python3
"""Generate ONLY disposable, non-installable test app shells; never read an existing app."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import struct

GIB = 1 << 30

def put(path, data, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("xb") as out:
        out.write(data)
        os.fchmod(out.fileno(), mode)

def bundle(path, exe, identifier, package_type="APPL"):
    path.mkdir(parents=True)
    put(path / "Info.plist", plistlib.dumps({
        "CFBundleIdentifier": identifier,
        "CFBundleExecutable": exe,
        "CFBundleName": path.stem,
        "CFBundlePackageType": package_type,
        "CFBundleVersion": "1",
        "CFBundleShortVersionString": "1.0",
    }))
    # Deliberately non-executable Mach-O header shape, no entry point, no code,
    # no valid signature and no provisioning profile. Never send to installer.
    put(path / exe, struct.pack("<8I", 0xfeedfacf, 0x0100000c, 0, 2, 0, 0, 0, 0), 0o755)

def generate(root, size=0):
    root.mkdir(mode=0o700, exist_ok=False)
    app = root / "Synthetic QA.app"
    bundle(app, "Fixture", "org.example.feather.directory")
    bundle(app / "PlugIns/Deep.appex", "Extension", "org.example.feather.directory.deep", "XPC!")
    bundle(app / "Frameworks/Foo.framework", "Foo", "org.example.feather.directory.framework", "FMWK")
    bundle(app / "PlugIns/Deep.appex/Frameworks/Bar.framework", "Bar",
           "org.example.feather.directory.deep.bar", "FMWK")
    bundle(app / "Watch/Nested.app", "Nested", "org.example.feather.directory.nested")
    put(app / "Resources/Repeat-1.bin", b"synthetic repeated data\0" * 4096)
    put(app / "Resources/Repeat-2.bin", b"synthetic repeated data\0" * 4096)
    put(app / "Resources/Empty.bin", b"")
    if size:
        path = app / "Resources/Large-Sparse.bin"
        with path.open("xb") as f:
            f.truncate(size * GIB + 17)
            f.seek(size * GIB + 9)
            f.write(b"P3-TAIL!")
        assert path.stat().st_size == size * GIB + 17
    return app

def digest_file(p):
    # For sparse boundary fixture, inspect sentinel only, not 30 GiB holes.
    # Do not represent sampled data as a whole-file hash.
    s = p.stat()
    with p.open("rb") as f:
        if s.st_size > 2 * GIB:
            start = f.read(32)
            f.seek(-32, os.SEEK_END)
            return {"first32": start.hex(), "last32": f.read(32).hex()}
        return {"sha256": hashlib.file_digest(f, "sha256").hexdigest()}

def evidence(app):
    out = {}
    for p in sorted(app.rglob("*")):
        s = p.lstat()
        assert not p.is_symlink()
        item = {"mode": stat.S_IMODE(s.st_mode), "links": s.st_nlink}
        if p.is_file():
            item.update({"bytes": s.st_size, "inode": s.st_ino, **digest_file(p)})
        out[str(p.relative_to(app))] = item
    return out

def freeze(app):
    for p in sorted(app.rglob("*"), key=lambda p: len(p.parts), reverse=True):
        p.chmod(stat.S_IMODE(p.lstat().st_mode) & ~0o222)
    app.chmod(0o555)

if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("fresh_directory", type=Path)
    p.add_argument("--sparse-gib", type=int, choices=(0, 20, 30), default=0)
    args = p.parse_args()
    app = generate(args.fresh_directory, args.sparse_gib)
    freeze(app)
    print(json.dumps(evidence(app), sort_keys=True))
