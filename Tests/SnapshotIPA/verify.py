"""End-to-end only: link the app's real C snapshot store + MiniZip + writer."""
import ctypes as C
import errno, hashlib, os, pathlib, plistlib, shutil, stat, sys, threading, time, uuid, zipfile

lib = C.CDLL(sys.argv[1])
base = pathlib.Path(sys.argv[2]); store = base/"cas"; dest = base/"out"; dest.mkdir()
enc = os.fsencode
class Stats(C.Structure):
    _fields_ = [(x,C.c_uint64) for x in ["logical","new","entries","manifest"]] + [("seal",C.c_char*65),("name",C.c_char*256)]
Stop = C.CFUNCTYPE(C.c_int, C.c_void_p)
Tick = C.CFUNCTYPE(None, C.c_void_p, C.c_int64, C.c_int64)
lib.fs_snapshot.argtypes = [C.c_int,C.c_char_p,C.c_char_p,C.c_char_p,Stop,Tick,C.c_void_p,C.POINTER(Stats)]
lib.FARWriteSnapshotIPA.argtypes = [C.c_char_p,C.c_char_p,C.c_char_p,C.c_int,C.c_uint64,Stop,Tick,C.c_void_p]
def operation(op, ver=None, path=None):
    s=Stats()
    rc = lib.fs_snapshot(op, enc(store), ver, enc(path) if path else None, Stop(), Tick(), None, C.byref(s))
    return rc,s
def archive(ver, path, level=1, reserve=1024, stop=None, tick=None):
    return lib.FARWriteSnapshotIPA(enc(store), ver, enc(path), level, reserve,
                                   Stop(stop) if stop else Stop(), Tick(tick) if tick else Tick(), None)
ids = [str(uuid.uuid4()).encode() for _ in range(3)]
app=base/"Pair.app"; app.mkdir()
(app/"_CodeSignature").mkdir();(app/"Empty").mkdir(); (app/"Alias").symlink_to("Resources.bin")
rng = os.urandom(2*1024*1024+31)
reusable = b'F'*220000
common = {"Info.plist":plistlib.dumps({"CFBundleExecutable":"Exe","CFBundleVersion":"1"}),
          "Resources.bin":rng,"Picture.png":reusable,"Zero":b""}
variants = [
    {"Exe":b"fixture exec A", "_CodeSignature/CodeResources":b"simulated signature 1"},
    {"Exe":b"fixture exec B", "_CodeSignature/CodeResources":b"simulated signature 2"},
]
for index, ver in enumerate(ids[:2]):
    for path,data in {**common, **variants[index]}.items():
        (app/path).write_bytes(data)
        os.chmod(app/path, (0o755 if index==0 else 0o711) if path=="Exe" else 0o644)
        os.utime(app/path,(1700000000,1700000000))
    rc,s = operation(1,ver,app)
    assert rc==0, ("capture",rc)
    assert s.logical==sum(map(len,{**common, **variants[index]}.values()))
    if index: assert s.new < len(rng)
    else: assert s.new >= len(rng)
both = [{p.stat().st_ino for p in (store/ver.decode()/"refs").iterdir()} for ver in ids[:2]]
assert len(both[0] & both[1]) >= 2, "fixtures must really share CAS payload inodes"
shutil.rmtree(app)  # from this point there is no source tree to fall back to

def verify(ver, level, output):
    i=ids.index(ver)
    with zipfile.ZipFile(output) as z:
        assert z.testzip() is None, "CRC validation"
        root = "Payload/Pair.app/"
        expected = {**common, **variants[i]}
        assert set(z.namelist())=={root+name for name in ["","_CodeSignature/","Empty/","Alias",*expected]}
        for name,data in expected.items():
            assert hashlib.sha256(z.read(root+name)).digest()==hashlib.sha256(data).digest()
        assert z.getinfo(root+"Empty/").is_dir()
        assert stat.S_ISLNK(z.getinfo(root+"Alias").external_attr >> 16) and z.read(root+"Alias")==b"Resources.bin"
        assert z.getinfo(root+"Exe").external_attr >>16 == (stat.S_IFREG | (0o755 if i==0 else 0o711))
        assert z.getinfo(root+"Exe").date_time == time.gmtime(1700000000)[:6]
        assert z.getinfo(root+"Picture.png").compress_type==(zipfile.ZIP_STORED if level in [0,-2] else zipfile.ZIP_DEFLATED)
    assert stat.S_IMODE(output.stat().st_mode)==0o600

for i,level in enumerate([0,1,-1,9,-2,1]):
    ver=ids[i%2]; out=dest/f"{i}.ipa"; updates=[]
    assert archive(ver,out,level,tick=lambda _,done,total: updates.append((done,total)))==0
    assert updates[-1][0]==updates[-1][1]>0 and all(x<=y for x,y in zip(updates,updates[1:]))
    verify(ver,level,out)
    prior=out.read_bytes()
    assert archive(ids[1],out)==errno.EEXIST and out.read_bytes()==prior
    out.unlink()
assert archive(ids[0],store/"bad.ipa")==errno.EINVAL
assert archive(ids[0],dest/"bad.ipa",reserve=(1<<64)-1)==errno.ENOSPC
cancelled=threading.Event()
assert archive(ids[0],dest/"cancel.ipa",stop=lambda _: int(cancelled.is_set()),
               tick=lambda _,done,total: cancelled.set() if done else None)==errno.ECANCELED
assert not list(dest.iterdir())

# While the real read lease is held, a second process-equivalent open/flock
# in the GC worker must wait. There is exactly one provisional IPA, no tree.
entered,release,gc_entered,gc_done = (threading.Event() for _ in range(4)); results=[]
out=dest/"parallel.ipa"
def tick(_, done, total):
    if done and not entered.is_set():
        entered.set();release.wait(10)
def gc():
    gc_entered.set();results.append(("gc",operation(5)[0]));gc_done.set()
a=threading.Thread(target=lambda: results.append(("write",archive(ids[0],out,tick=tick))))
a.start()
try:
    assert entered.wait(8)
    temps=list(dest.iterdir())
    assert len(temps)==1 and temps[0].name.startswith(".snapshot-ipa-") and temps[0].is_file() and not out.exists()
    g=threading.Thread(target=gc);g.start();assert gc_entered.wait(2) and not gc_done.wait(.2)
finally:release.set()
a.join(10);g.join(10)
assert sorted(results)==[("gc",0),("write",0)],results
verify(ids[0],1,out);out.unlink()

# Late seal failure must discard a completely streamed archive; object SHA
# mismatch must also fail without publication. Never repair bad private input.
seal=store/ids[0].decode()/"seal"; old=seal.read_bytes()
seal.chmod(0o600);seal.write_bytes(bytes([old[0]^1])+old[1:]);seal.chmod(0o400)
assert archive(ids[0],dest/"bad.ipa")==errno.EBADMSG and not list(dest.iterdir())
seal.chmod(0o600);seal.write_bytes(old);seal.chmod(0o400)
missing=next(p for p in (store/ids[0].decode()/"refs").iterdir() if p.stat().st_size>1024)
missing.chmod(0o600)
with missing.open("r+b") as f:
    b=f.read(1);f.seek(0);f.write(bytes([b[0]^1]))
missing.chmod(0o400)
assert archive(ids[0],dest/"bad.ipa")==errno.EBADMSG and not list(dest.iterdir())
print("PASS real CAS -> streamed ZIP: versions/physical sharing, 5 levels, exact bytes/CRC/modes/time/links, one provisional file, GC exclusion, late SHA/cancel/disk/no-clobber")
