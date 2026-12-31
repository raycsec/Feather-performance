"""End-to-end only: link the app's real C snapshot store + MiniZip + writer."""
import ctypes as C
import errno, hashlib, os, pathlib, plistlib, shutil, stat, struct, sys, threading, time, uuid, zipfile, zlib

lib = C.CDLL(sys.argv[1])
base = pathlib.Path(sys.argv[2]); store = base/"cas"; dest = base/"out"; dest.mkdir()
enc = os.fsencode
class Stats(C.Structure):
    _fields_ = [(x,C.c_uint64) for x in ["logical","new","entries","manifest"]] + [("seal",C.c_char*65),("name",C.c_char*256),("stored",C.c_uint64)]
lib.fs_snapshot_stats_size.argtypes=[]
lib.fs_snapshot_stats_size.restype=C.c_size_t
assert C.sizeof(Stats)==lib.fs_snapshot_stats_size(), "stale foreign-function output buffer layout"
Stop = C.CFUNCTYPE(C.c_int, C.c_void_p)
Tick = C.CFUNCTYPE(None, C.c_void_p, C.c_int64, C.c_int64)
lib.fs_snapshot.argtypes = [C.c_int,C.c_char_p,C.c_char_p,C.c_char_p,Stop,Tick,C.c_void_p,C.POINTER(Stats)]
lib.FARWriteSnapshotIPA.argtypes = [C.c_char_p,C.c_char_p,C.c_char_p,C.c_int,C.c_uint64,Stop,Tick,C.c_void_p]
lib.FARWriteSnapshotIPAWithWorkers.argtypes = [C.c_char_p,C.c_char_p,C.c_char_p,C.c_char_p,C.c_int,C.c_uint64,C.c_uint,Stop,Tick,C.c_void_p]
def adaptive(ver,path,workers=4,generation=None,reserve=1024,stop=None,tick=None):
    return lib.FARWriteSnapshotIPAWithWorkers(enc(store),ver,generation,enc(path),-2,reserve,workers,
            Stop(stop) if stop else Stop(),Tick(tick) if tick else Tick(),None)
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
# A real one-pixel PNG, intentionally named .json. Plaintext masquerading
# as .png must *not* be classified as compressed.
def png_chunk(tag, data):
    return struct.pack(">I",len(data))+tag+data+struct.pack(">I",zlib.crc32(tag+data))
png = (bytes.fromhex("89504e470d0a1a0a") + png_chunk(b"IHDR",struct.pack(">IIBBBBB",1,1,8,2,0,0,0))
       + png_chunk(b"IDAT",zlib.compress(b"\0\0\x80\xff")) + png_chunk(b"IEND",b""))
reusable = (b'{"ordinary":"text"}\n')*15000
common = {"Info.plist":plistlib.dumps({"CFBundleExecutable":"Exe","CFBundleVersion":"1"}),
          "Resources.bin":rng,"Picture.png":reusable,"Image.json":png,"Zero":b""}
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
        assert z.getinfo(root+"Picture.png").compress_type==(zipfile.ZIP_STORED if level==0 else zipfile.ZIP_DEFLATED)
        assert z.getinfo(root+"Image.json").compress_type==(zipfile.ZIP_STORED if level in [0,-2] else zipfile.ZIP_DEFLATED)
        if level==-2: assert z.getinfo(root+"Zero").compress_type==zipfile.ZIP_STORED
    assert stat.S_IMODE(output.stat().st_mode)==0o600

for i,level in enumerate([0,1,-1,9,-2,1]):
    ver=ids[i%2]; out=dest/f"{i}.ipa"; updates=[]
    assert archive(ver,out,level,tick=lambda _,done,total: updates.append((done,total)))==0
    assert updates[-1][0]==updates[-1][1]>0 and all(x<=y for x,y in zip(updates,updates[1:]))
    verify(ver,level,out)
    prior=out.read_bytes()
    assert archive(ids[1],out)==errno.EEXIST and out.read_bytes()==prior
    out.unlink()
# Actual parallel member pipeline: same CAS and publication contract for
# pressures below/above the normal 2-6 worker budget, no directory fallback.
for lanes in (1,2,4,6,100):
    out=dest/f"bounded-{lanes}.ipa";updates=[]
    assert adaptive(ids[0],out,workers=lanes,tick=lambda _,d,t:updates.append((d,t)))==0
    verify(ids[0],-2,out)
    assert updates[-1][0]==updates[-1][1] and all(x<=y for x,y in zip(updates,updates[1:]))
    before=hashlib.sha256(out.read_bytes()).digest()
    assert adaptive(ids[1],out)==errno.EEXIST and hashlib.sha256(out.read_bytes()).digest()==before
    out.unlink()
assert adaptive(ids[0],dest/"wrong-key.ipa",generation=b"0"*64)==errno.ESTALE and not list(dest.iterdir())
assert adaptive(ids[0],dest/"space.ipa",reserve=(1<<64)-1)==errno.ENOSPC and not list(dest.iterdir())
halt=threading.Event()
assert adaptive(ids[0],dest/"cancel-raw.ipa",stop=lambda _:int(halt.is_set()),tick=lambda _,d,t:halt.set() if d>1024*1024 else None)==errno.ECANCELED and not list(dest.iterdir())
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

# The store can represent more names/permissions than a portable IPA should
# publish. Fail rather than change the bytes, follow links, or drop set-id.
bad=base/"Unsafe.app";bad.mkdir();(bad/"Info.plist").write_bytes(b"stub")
(bad/"badlink").symlink_to("wrong\\name"); badver=ids[2]
assert operation(1,badver,bad)[0]==0
assert archive(badver,dest/"unsupported.ipa")==errno.EBADMSG and not list(dest.iterdir())
(bad/"badlink").unlink()
(bad/"file").write_bytes(b"do not execute");(bad/"file").chmod(0o4755)
badver=str(uuid.uuid4()).encode();assert operation(1,badver,bad)[0]==0
assert archive(badver,dest/"special.ipa")==errno.ENOTSUP and not list(dest.iterdir())

# Late seal failure must discard a completely streamed archive; object SHA
# mismatch must also fail without publication. Never repair bad private input.
seal=store/ids[0].decode()/"seal"; old=seal.read_bytes()
seal.chmod(0o600);seal.write_bytes(bytes([old[0]^1])+old[1:]);seal.chmod(0o400)
assert archive(ids[0],dest/"bad.ipa")==errno.EBADMSG and not list(dest.iterdir())
assert adaptive(ids[0],dest/"bad-parallel.ipa")==errno.EBADMSG and not list(dest.iterdir())
seal.chmod(0o600);seal.write_bytes(old);seal.chmod(0o400)
missing=next(p for p in (store/ids[0].decode()/"refs").iterdir() if p.stat().st_size>1024)
missing.chmod(0o600)
with missing.open("r+b") as f:
    b=f.read(1);f.seek(0);f.write(bytes([b[0]^1]))
missing.chmod(0o400)
assert archive(ids[0],dest/"bad.ipa")==errno.EBADMSG and not list(dest.iterdir())
assert adaptive(ids[0],dest/"bad-parallel.ipa")==errno.EBADMSG and not list(dest.iterdir())
print("PASS real CAS -> streamed ZIP: versions/physical sharing, 5 levels, exact bytes/CRC/modes/time/links, one provisional file, GC exclusion, late SHA/cancel/disk/no-clobber")

if os.environ.get("FEATHER_LARGE_SNAPSHOT_TEST") == "1":
    # Independent store: previous fixtures intentionally damaged their CAS.
    store = base/"large-cas"; ver = str(uuid.uuid4()).encode(); app=base/"Big.app"; app.mkdir()
    (app/"Info.plist").write_bytes(b"test")
    size=2**32+65537; big=app/"extent"
    with big.open("wb") as f:
        f.seek(size-4);f.write(b"TAIL")
    rc,s=operation(1,ver,app);assert rc==0 and s.logical==size+4,(rc,s.logical)
    assert s.new<3*1024*1024,"repeated zero extents must be physically shared"
    shutil.rmtree(app);out=dest/"big.ipa"
    assert adaptive(ver,out,workers=4)==0
    with zipfile.ZipFile(out) as z:
        info=z.getinfo("Payload/Big.app/extent")
        assert info.file_size==size and info.extract_version>=45
        digest=hashlib.sha256();expected=hashlib.sha256();zero=bytes(1024*1024)
        with z.open(info) as f:
            # Reading to EOF independently verifies MiniZip's stored CRC.
            while data:=f.read(len(zero)):digest.update(data)
        n=size-4
        while n:
            k=min(n,len(zero));expected.update(zero[:k]);n-=k
        expected.update(b"TAIL")
        assert digest.digest()==expected.digest()
    print(f"PASS real {size:,}-byte member -> ZIP64, {s.new:,} unique object bytes, {out.stat().st_size:,}-byte IPA")
