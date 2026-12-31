"""Run on Linux or macOS. Generated fixtures only. No app, identity or key is read."""
import concurrent.futures
import ctypes as C
import errno
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid

CORE = Path(__file__).resolve().parents[2] / 'Feather/Backend/Snapshots/FeatherSnapshot.c'
APPLE = sys.platform == 'darwin'
BLOCK = 1024 * 1024
CAPTURE, RESTORE, VALIDATE, DELETE, GC, EXISTS = range(1, 7)
U, P = C.c_uint64, C.c_void_p
PROGRESS = C.CFUNCTYPE(None, P, C.c_int64, C.c_int64)
CANCEL = C.CFUNCTYPE(C.c_int, P)
class Stats(C.Structure):
    _fields_ = [(k, U) for k in ('logical_bytes','new_payload_bytes','entries','manifest_bytes')] + [
        ('seal',C.c_char * 65),('app_name',C.c_char * 256),('new_stored_bytes',U)]
def lib_at(path):
    lib = C.CDLL(str(path))
    lib.fs_snapshot_stats_size.argtypes=[];lib.fs_snapshot_stats_size.restype=C.c_size_t
    assert C.sizeof(Stats)==lib.fs_snapshot_stats_size(), "stale foreign-function output buffer layout"
    lib.fs_snapshot.argtypes = [C.c_int,C.c_char_p,C.c_char_p,C.c_char_p,P,P,P,C.POINTER(Stats)]
    return lib
def build(path, extra=()):
    subprocess.run(['cc','-O2','-Wall','-Wextra','-Werror','-dynamiclib' if APPLE else '-shared',
                    '-fPIC',*extra,str(CORE),'-lz','-o',str(path),*(() if APPLE else ('-lcrypto',))],check=True)
    return lib_at(path)
def call(lib, op, store, version=None, path=None, cancel=None, progress=None):
    s = Stats()
    rc = lib.fs_snapshot(op,os.fsencode(store),version.encode() if version else None,os.fsencode(path) if path else None,
                         cancel,progress,None,C.byref(s))
    if rc: raise OSError(rc, os.strerror(rc))
    return s
def files(app):
    result = {}
    for p in [app,*sorted(app.rglob('*'))]:
        s = p.lstat()
        data = os.readlink(p) if p.is_symlink() else None if p.is_dir() else hashlib.sha256(p.read_bytes()).digest()
        result[str(p.relative_to(app))] = (s.st_mode,s.st_mtime_ns,data)
    return result
def new(): return str(uuid.uuid4())
class Snapshots(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.builddir = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.builddir.cleanup)
        cls.so = Path(cls.builddir.name) / 'snapshot.so'
        cls.lib = build(cls.so)
    def setUp(self):
        t = tempfile.TemporaryDirectory(); self.addCleanup(t.cleanup)
        self.root = Path(t.name); self.app = self.root/'Library.app'
        self.app.mkdir(); self.db = self.root/'store'; self.v = new()
        self.out = self.root/'out'; self.out.mkdir()
    def runop(self, op, v=None, path=None, **opts):
        return call(self.lib,op,self.db,v,path,**opts)
    def capture(self, app=None, v=None):
        return self.runop(CAPTURE,v or self.v,app or self.app)
    def test_real_byte_overlay_global_dedup_and_gc(self):
        # Signing can change Mach-O header and trailing bytes within the SAME block.
        obj=os.urandom(BLOCK)
        p=self.app/'Binary'; p.write_bytes(obj); p.chmod(0o751)
        (self.app/'Localized').mkdir(); (self.app/'Localized'/'OtherName').write_bytes(obj)
        (self.app/'empty').touch(); (self.app/'link').symlink_to('Binary')
        os.utime(p,ns=(1710000000123456789,)*2)
        first=files(self.app); s=self.capture()
        self.assertEqual((s.logical_bytes,s.new_payload_bytes),(2*BLOCK,BLOCK))
        self.assertEqual(len(s.seal),64); self.assertGreater(s.manifest_bytes,0)
        # Another bundle name + different path; no baseline version/path hint.
        b=self.root/'Renamed.app'; b.mkdir(); q=b/'AnotherExecutable'
        change1=bytes(x^0xff for x in obj[:17]); change2=bytes(x^0xff for x in obj[-19:])
        q.write_bytes(change1+obj[17:-19]+change2); q.chmod(0o711)
        (b/'SharedDifferentPath').write_bytes(obj); (b/'FileLink').symlink_to('AnotherExecutable')
        second=files(b); v2=new(); d=self.capture(b,v2)
        self.assertEqual((d.new_payload_bytes,d.logical_bytes),(36,2*BLOCK))
        self.assertEqual(self.runop(VALIDATE,v2).seal,d.seal)
        shutil.rmtree(b); shutil.rmtree(self.app)
        self.assertEqual(self.runop(RESTORE,self.v,self.out).seal,s.seal); self.assertEqual(files(self.out/self.app.name),first)
        self.runop(DELETE,self.v)
        self.assertEqual(self.runop(RESTORE,v2,self.out).seal,d.seal); self.assertEqual(files(self.out/b.name),second)
        # Materialization is not a writable hardlink into authoritative storage.
        (self.out/b.name/q.name).write_bytes(b'local mutation')
        self.assertEqual(self.runop(VALIDATE,v2).seal,d.seal)
        with self.assertRaises(OSError): self.runop(RESTORE,v2,self.out)
        self.runop(DELETE,v2)
        self.assertFalse(list((self.db/'objects').glob('*/*')))
        self.assertFalse(list((self.db/'hints').iterdir()))
    def test_readonly_root_same_parent_publication_and_abort(self):
        sub=self.app/'Nested';sub.mkdir();(sub/'asset').write_bytes(b'owned read-only fixture')
        (sub/'asset').chmod(0o444);sub.chmod(0o555);self.app.chmod(0o555)
        source_ino=self.app.stat().st_ino
        snap=self.capture()
        result=self.runop(RESTORE,self.v,self.out)
        saved=self.out/self.app.name
        self.assertEqual(result.seal,snap.seal); self.assertEqual(saved.stat().st_mode & 0o777,0o555)
        self.assertEqual((saved/'Nested').stat().st_mode & 0o777,0o555)
        self.assertEqual((saved/'Nested/asset').read_bytes(),b'owned read-only fixture')
        # A pre-existing destination is never replaced; the private restored
        # tree (already 0555 at late publication) can still be cleaned.
        ino=saved.stat().st_ino
        with self.assertRaises(OSError) as refused:self.runop(RESTORE,self.v,self.out)
        self.assertEqual(refused.exception.errno,errno.EEXIST)
        self.assertEqual(saved.stat().st_ino,ino)
        self.assertFalse(list(self.out.glob('.fs-restore-*')))
        self.assertEqual(self.app.stat().st_ino,source_ino)
        self.assertEqual(self.app.stat().st_mode&0o777,0o555)
        # Tear down only the copies owned by this test.
        saved.chmod(0o700);(saved/'Nested').chmod(0o700)
        self.app.chmod(0o700);sub.chmod(0o700)

    def test_mixed_codec_and_legacy_raw_need_no_rewrites(self):
        base=(b'captured original resource bytes.'*BLOCK)[:BLOCK]
        p=self.app/'Text';p.write_bytes(base)
        # Historical raw data has no reserved prefixes.
        old=(b'FSOBCODE'+os.urandom(BLOCK-8));(self.app/'legacy').write_bytes(old)
        raw_api=self.lib.fs_snapshot_capture_policy
        raw_api.argtypes=[C.c_char_p,C.c_char_p,C.c_char_p,C.c_int,P,P,P,C.POINTER(Stats)]
        rawdb=self.root/'old';rawv=new();oldstats=Stats()
        self.assertEqual(raw_api(os.fsencode(rawdb),rawv.encode(),os.fsencode(self.app),0,None,None,None,C.byref(oldstats)),0)
        self.assertEqual(oldstats.new_stored_bytes,2*BLOCK)
        initial=self.capture()
        self.assertEqual(initial.new_payload_bytes,2*BLOCK)
        self.assertTrue(BLOCK<initial.new_stored_bytes<BLOCK+16000)
        sha=hashlib.sha256(base).hexdigest();obj=self.db/'objects'/f'{int(sha[0],16):02x}'/sha
        self.assertEqual(obj.read_bytes()[:8],b'FSOBCODE');ino=obj.stat().st_ino
        nxt=new();again=self.capture(v=nxt);self.assertEqual((again.new_payload_bytes,again.new_stored_bytes),(0,0))
        self.assertEqual(obj.stat().st_ino,ino)
        v2=new();changed=b'!' + base[1:-1]+b'?';p.write_bytes(changed)
        delta=self.capture(v=v2);self.assertEqual(delta.new_stored_bytes,2)
        self.runop(DELETE,self.v);self.runop(DELETE,nxt);self.runop(RESTORE,v2,self.out)
        self.assertEqual((self.out/self.app.name/'Text').read_bytes(),changed)
        self.assertEqual((self.out/self.app.name/'legacy').read_bytes(),old)
        # Old *uncompressed* representation stays independently readable.
        self.assertEqual(call(self.lib,VALIDATE,rawdb,rawv).seal,oldstats.seal)
        obj.chmod(0o600)
        with obj.open('ab') as f:f.write(b'garbage beyond codec stream')
        obj.chmod(0o400)
        with self.assertRaises(OSError):self.runop(VALIDATE,v2)
    @unittest.skipUnless(APPLE,'Apple codesign and Mach-O host only')
    def test_real_generated_macho_signature_survives_independent_restore(self):
        import plistlib
        contents=self.app/'Contents';mac=contents/'MacOS';mac.mkdir(parents=True)
        (contents/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'org.example.fixture',
            'CFBundleExecutable':'demo','CFBundleName':'demo','CFBundleVersion':'1','CFBundlePackageType':'APPL'}))
        src=self.root/'main.c';src.write_text('int main(void){return 0;}')
        subprocess.run(['clang',str(src),'-o',str(mac/'demo')],check=True)
        def verify(app):
            subprocess.run(['codesign','--verify','--strict',str(app)],check=True)
        proof={}
        for ident,v in [('first',self.v),('second',new())]:
            subprocess.run(['codesign','--force','--sign','-','--identifier','org.example.'+ident,str(self.app)],check=True)
            verify(self.app);self.capture(v=v);proof[v]=files(self.app)
        shutil.rmtree(self.app)
        for v,expected in proof.items():
            dest=self.out/v;dest.mkdir();self.runop(RESTORE,v,dest)
            verify(dest/self.app.name);self.assertEqual(files(dest/self.app.name),expected)
    def test_dense_signature_literal_ranges(self):
        a=os.urandom(BLOCK);p=self.app/'App';p.write_bytes(a);self.capture()
        b=os.urandom(33)+a[33:-130000]+os.urandom(130000)
        p.write_bytes(b);v=new();s=self.capture(v=v)
        self.assertEqual(s.new_payload_bytes,sum(x!=y for x,y in zip(a,b)))
        self.assertLess(s.manifest_bytes,10000)
        self.runop(RESTORE,v,self.out);self.assertEqual((self.out/self.app.name/'App').read_bytes(),b)
    def test_whole_file_vs_partial_object_digest(self):
        base=(b'01234567'*BLOCK)[:BLOCK]
        p=self.app/'Asset';p.write_bytes(base);self.capture()
        # A single span can cover only a prefix of a larger decoded object.
        # Its key is NOT the file digest; both reconstruction and digest must match.
        prefix=base[:BLOCK-63];p.write_bytes(prefix);v=new();s=self.capture(v=v)
        self.assertEqual(s.new_payload_bytes,0)
        self.runop(RESTORE,v,self.out)
        self.assertEqual((self.out/self.app.name/p.name).read_bytes(),prefix)
        # Single whole-object fast path must still check the independently
        # recorded file digest *before* reporting end_file to a stream sink.
        from test_import_sink import Sink, ENTRY, BYTES, END
        ends=[];sink=Sink(ENTRY(lambda *_:0),BYTES(lambda *_:0),END(lambda _:ends.append(1) or 0))
        stream=self.lib.fs_snapshot_stream
        stream.argtypes=[C.c_char_p,C.c_char_p,C.POINTER(Sink),P,P,P,C.POINTER(Stats)]
        args=(bytes(self.db),self.v.encode(),C.byref(sink),None,None,None,C.byref(Stats()))
        self.assertEqual(stream(*args),0);self.assertEqual(ends,[1]);ends.clear()
        mf=self.db/self.v/'manifest';blob=bytearray(mf.read_bytes())
        digest=hashlib.sha256(base).digest();self.assertEqual(blob[-33:-1],digest)
        blob[-2]^=1;mf.chmod(0o600);mf.write_bytes(blob);mf.chmod(0o400)
        self.assertEqual(stream(*args),errno.EBADMSG);self.assertFalse(ends)

    def test_alternating_overlay_cache_rejects_in_lease_damage(self):
        import random
        base=random.Random(212).randbytes(BLOCK);delta=bytearray(base)
        # 65 alternating spans per logical block, including unaligned boundaries.
        offsets=list(range(8191,BLOCK,32767));literals=bytearray()
        for i in offsets:
            delta[i]^=127;literals.append(delta[i])
        p=self.app/'Code';p.write_bytes(base*2);self.capture()
        p.write_bytes(delta*2);v=new();s=self.capture(v=v)
        self.assertEqual(s.new_payload_bytes,len(offsets))
        self.runop(RESTORE,v,self.out)
        actual=self.out/self.app.name/p.name
        self.assertEqual(actual.read_bytes(),delta*2);shutil.rmtree(self.out/self.app.name)
        for original in (base,literals):
            key=hashlib.sha256(original).hexdigest();obj=self.db/'objects'/f'{int(key[0],16):02x}'/key
            data=obj.read_bytes();stamp=obj.stat().st_mtime_ns;events=[]
            def change(_,done,total):
                if done!=BLOCK:return
                events.append(done);obj.chmod(0o600)
                with obj.open('r+b') as f:f.write(bytes([data[0]^1]))
                os.utime(obj,ns=(stamp,stamp));obj.chmod(0o400)
            with self.assertRaises(OSError):
                self.runop(RESTORE,v,self.out,progress=PROGRESS(change))
            self.assertEqual(events,[BLOCK]);self.assertFalse(list(self.out.iterdir()))
            obj.chmod(0o600);obj.write_bytes(data);obj.chmod(0o400)
            self.runop(VALIDATE,v)

    def test_damage_never_publishes_output(self):
        (self.app/'data').write_bytes(os.urandom(BLOCK+125)); s=self.capture()
        with self.assertRaises(OSError): self.capture() # ID never overwritten
        self.assertEqual(self.runop(VALIDATE,self.v).seal,s.seal)
        p=next((self.db/'objects').glob('*/*')); p.chmod(0o600)
        with p.open('r+b') as f:
            x=f.read(1);f.seek(0);f.write(bytes([x[0]^0xff]))
        p.chmod(0o400)
        for op,dest in [(RESTORE,self.out),(VALIDATE,None)]:
            with self.assertRaises(OSError): self.runop(op,self.v,dest)
        self.assertFalse(list(self.out.iterdir()))
        with self.assertRaises(OSError): self.capture(v=new())
    def test_repeated_input_raw_match_does_not_hide_changed_canonical(self):
        # Three equal blocks exercise same-transaction verified-buffer reuse.
        # Inject a trusted fixture fault only AFTER the second block supplied
        # a verified buffer: a current inode mismatch must reject publication.
        data=os.urandom(BLOCK);(self.app/'Repeat').write_bytes(data*3)
        d=hashlib.sha256(data).hexdigest();obj=self.db/'objects'/f'{int(d[0],16):02x}'/d
        touched=[]
        def alter(_,done,total):
            if done!=2*BLOCK or touched:return
            touched.append(1);stamp=obj.stat().st_mtime_ns;obj.chmod(0o600)
            with obj.open('r+b') as f:f.seek(BLOCK-1);f.write(bytes([data[-1]^1]))
            os.utime(obj,ns=(stamp,stamp));obj.chmod(0o400)
        with self.assertRaises(OSError):self.runop(CAPTURE,self.v,self.app,progress=PROGRESS(alter))
        self.assertEqual(touched,[1])
        self.assertFalse((self.db/self.v).exists())
        self.assertFalse((self.db/'.stage').exists())

    def test_manifest_corruption_and_missing_reference_block_gc(self):
        (self.app/'orig').write_bytes(b'content')
        self.capture(); (self.db/self.v/'seal').chmod(0o600); (self.db/self.v/'seal').write_bytes(b'X'*32)
        with self.assertRaises(OSError): self.runop(RESTORE,self.v,self.out)
        self.assertFalse(list(self.out.iterdir()))
        next((self.db/self.v/'refs').iterdir()).unlink()
        with self.assertRaises(OSError): self.runop(GC)
        self.assertEqual(len(list((self.db/'objects').glob('*/*'))),1)
    def gc_checked(self,apply=False,cancel=None):
        api=self.lib.fs_snapshot_gc_collect if apply else self.lib.fs_snapshot_gc_preview
        api.argtypes=[C.c_char_p,P,P,C.POINTER(U),C.POINTER(U)]
        count=U(99);size=U(99)
        rc=api(os.fsencode(self.db),cancel,None,C.byref(count),C.byref(size))
        return rc,count.value,size.value
    def test_checked_gc_counts_verified_unique_orphans_and_leaves_other_links(self):
        self.assertEqual(self.gc_checked(),(0,0,0));self.assertFalse(self.db.exists())
        (self.app/'live').write_bytes(b'live');self.capture()
        bare=self.root/'Orphan.app';bare.mkdir()
        (bare/'encoded').write_bytes(b'z'*BLOCK);(bare/'raw').write_bytes(os.urandom(BLOCK))
        (bare/'extra-link').write_bytes(b'pinned by an extra link')
        v=new();self.capture(bare,v)
        ext=self.root/'retained'
        key=hashlib.sha256((bare/'extra-link').read_bytes()).hexdigest()
        retain=self.db/'objects'/f'{int(key[0],16):02x}'/key
        os.link(retain,ext);shutil.rmtree(self.db/v)
        objects=list((self.db/'objects').glob('*/*'))
        orphans=[p for p in objects if p.stat().st_nlink==1]
        self.assertEqual(len(orphans),2)
        expected=(0,2,sum(p.stat().st_blocks*512 for p in orphans))
        self.assertEqual(self.gc_checked(),expected);self.assertTrue(all(p.exists() for p in orphans))
        self.assertEqual(self.gc_checked(True),expected)
        self.assertTrue(ext.exists() and retain.exists());self.assertFalse(any(p.exists() for p in orphans))
        self.runop(VALIDATE,self.v);self.assertEqual(self.gc_checked(),(0,0,0))
    def test_checked_gc_refuses_entire_collection_on_any_anomaly(self):
        (self.app/'keep').write_bytes(b'live');self.capture()
        def make_object(data):
            key=hashlib.sha256(data).hexdigest();p=self.db/'objects'/f'{int(key[0],16):02x}'/key
            p.parent.mkdir(mode=0o700,exist_ok=True);p.write_bytes(data);p.chmod(0o400);return p
        good=make_object(b'canonical orphan');bad=make_object(b'first representation')
        def refused():
            for apply in (False,True):
                rc,n,b=self.gc_checked(apply)
                self.assertNotEqual(rc,0);self.assertEqual((n,b),(0,0));self.assertTrue(good.exists())
        bad.chmod(0o600);refused();bad.chmod(0o400)
        bad.chmod(0o600);bad.write_bytes(b'wrong logical hash!!');bad.chmod(0o400);refused()
        bad.chmod(0o600);bad.write_bytes(b'first representation');bad.chmod(0o400)
        wrong=self.db/'objects'/f'{(int(bad.name[0],16)+1)%16:02x}'/bad.name
        wrong.parent.mkdir(mode=0o700,exist_ok=True);bad.rename(wrong);refused();wrong.rename(bad)
        for path in (self.db/'unknown', self.db/'objects'/'10', self.db/'hints'/'wrong'):
            path.write_text('non-library data');refused();self.assertEqual(path.read_text(),'non-library data');path.unlink()
        stage=self.db/'.stage';stage.mkdir();(stage/'unknown').touch()
        for apply in (False,True):self.assertEqual(self.gc_checked(apply),(errno.EBUSY,0,0))
        self.assertTrue((stage/'unknown').exists());shutil.rmtree(stage)
        self.assertEqual(self.gc_checked(True,CANCEL(lambda _:1)),(errno.ECANCELED,0,0))
        self.assertTrue(good.exists())
        next((self.db/self.v/'refs').iterdir()).unlink();refused()
    def test_preflight_includes_tiny_file_allocations(self):
        # Substitute only the maximum available-byte reading. Do not fill a disk.
        cap=self.root/'limit.c';cap.write_text('#include <stdint.h>\nstatic uint64_t cap=UINT64_MAX;\nvoid set_free(uint64_t n){cap=n;}\nuint64_t fs_test_available_bytes(void){return cap;}\n')
        lib=build(self.root/'capacity.so',['-DFEATHER_SNAPSHOT_TEST_CAPACITY',str(cap)])
        for i in range(200):(self.app/f'tiny-{i}').write_bytes(b'x')
        call(lib,CAPTURE,self.db,self.v,self.app)
        lib.set_free.argtypes=[U];lib.set_free(32*1024**2+64*1024)
        progress=[];cb=PROGRESS(lambda _,n,total:progress.append(n))
        with self.assertRaises(OSError) as e:call(lib,RESTORE,self.db,self.v,self.out,progress=cb)
        self.assertEqual(e.exception.errno,errno.ENOSPC);self.assertEqual(progress,[])
        self.assertFalse(list(self.out.iterdir()))
    def test_unsupported_input_and_cancellation_never_publish(self):
        a=self.app/'a';a.write_bytes(os.urandom(3*BLOCK));os.link(a,self.app/'hard')
        with self.assertRaises(OSError): self.capture()
        (self.app/'hard').unlink()
        l=self.app/'outside';l.symlink_to('../outside')
        with self.assertRaises(OSError): self.capture()
        l.unlink()
        done=[False]
        stop=CANCEL(lambda _:done[0]);progress=PROGRESS(lambda *args:done.__setitem__(0,True))
        with self.assertRaises(OSError) as caught:self.runop(CAPTURE,self.v,self.app,cancel=stop,progress=progress)
        self.assertEqual(caught.exception.errno,errno.ECANCELED)
        self.assertFalse((self.db/self.v).exists());self.assertFalse((self.db/'.stage').exists())
        self.assertFalse(list((self.db/'objects').glob('*/*')))
        self.assertTrue(a.exists())
    def test_interrupted_writer_reopens_and_recovers(self):
        p=self.app/'a';p.write_bytes(os.urandom(2*BLOCK))
        # Kill the child exactly after installing a referenced block but before commit.
        pid=os.fork()
        if not pid:
            progress=PROGRESS(lambda *_:os._exit(37))
            self.runop(CAPTURE,self.v,self.app,progress=progress);os._exit(1)
        _,status=os.waitpid(pid,0);self.assertEqual(os.waitstatus_to_exitcode(status),37)
        self.assertFalse((self.db/self.v).exists());self.assertTrue((self.db/'.stage').exists())
        self.runop(GC);self.assertFalse(list((self.db/'objects').glob('*/*')))
        self.capture()
    def test_paged_catalog_and_selective_verified_read(self):
        large=os.urandom(2*BLOCK);(self.app/'large').write_bytes(large)
        d=self.app/'Sub';d.mkdir()
        for i in range(190):(d/f'f{i}').write_bytes(f'entry {i}'.encode())
        (self.app/'ln').symlink_to('Sub/f5')
        orig=self.capture()
        # No payload read, not even during cold index build. Unrelated corruption
        # cannot force a small-file read to decompress/materialize a whole app.
        sha=hashlib.sha256(large[:BLOCK]).hexdigest()
        damaged=self.db/'objects'/f'{int(sha[:1],16):02x}'/sha
        damaged.chmod(0o600);damaged.write_bytes(b'damaged');damaged.chmod(0o400)
        visit=C.CFUNCTYPE(C.c_int,P,C.c_char_p,C.c_int,C.c_uint32,C.c_int64,U,C.c_char_p)
        sink=C.CFUNCTYPE(C.c_int,P,P,C.c_size_t)
        pg=self.lib.fs_snapshot_page;pg.argtypes=[C.c_char_p,C.c_char_p,C.c_char_p,U,C.c_uint,visit,P,P,P,C.POINTER(U),C.POINTER(C.c_int)]
        rd=self.lib.fs_snapshot_read;rd.argtypes=[C.c_char_p,C.c_char_p,C.c_char_p,U,sink,P,P]
        found=[];seen=[]
        def unique(_,p,t,m,ts,size,l):found.append((p.decode(),t,size));return 0
        cb=visit(unique);gen=C.create_string_buffer(65);nextidx=U();more=C.c_int()
        def page(start=0,token=None,limit=67):
            return pg(os.fsencode(self.db),self.v.encode(),token,start,limit,cb,None,None,gen,C.byref(nextidx),C.byref(more))
        self.assertEqual(page(),0);self.assertEqual((len(found),more.value,gen.value),(67,1,orig.seal));seen+=found;found=[]
        self.assertEqual(page(nextidx.value,b'0'*64),errno.ESTALE)
        self.assertEqual(page(limit=129),errno.EINVAL)
        while more.value:
            self.assertEqual(page(nextidx.value,gen.value),0);seen+=found;found=[]
        self.assertEqual(len(seen),193);self.assertEqual(len({r[0] for r in seen}),193)
        self.assertIn(('Sub/f13',ord('F'),8),seen)
        def read(path,limit):
            out=bytearray()
            def data(_,p,n):out.extend(C.string_at(p,n));return 0
            code=rd(os.fsencode(self.db),self.v.encode(),path.encode(),limit,sink(data),None,None)
            return code,bytes(out) if not code else None
        self.assertEqual(read('Sub/f13',64),(0,b'entry 13'))
        self.assertEqual(read('Sub/f13',2)[0],errno.EFBIG);self.assertEqual(read('ln',100)[0],errno.EINVAL)
        self.assertEqual(read('../Sub/f13',100)[0],errno.EINVAL);self.assertNotEqual(read('large',3*BLOCK)[0],0)
        offsets=self.db/self.v/'catalog-v1/offsets'
        with offsets.open('r+b') as f:f.write(bytes([255])*8)
        self.assertEqual(page(),0);self.assertEqual(len(found),67)  # corrupt derived index rebuilt, no duplicate delivery
        self.assertEqual(read('Sub/missing',10)[0],errno.ENOENT)
    def test_late_source_mutation_rejects_capture(self):
        a=self.app/'a';b=self.app/'b';a.write_bytes(os.urandom(BLOCK));b.write_bytes(os.urandom(BLOCK))
        initial=[p.stat().st_mtime_ns for p in (a,b)]
        def progress(_,done,total):
            if done==total:
                for p,m in zip((a,b),initial):
                    with p.open('r+b') as f:f.write(b'late')
                    os.utime(p,ns=(m,m))  # size and mtime alone are insufficient
        with self.assertRaises(OSError):self.runop(CAPTURE,self.v,self.app,progress=PROGRESS(progress))
        self.assertFalse((self.db/self.v).exists())
    def test_bounded_summary_seal_and_older_format(self):
        visitor=C.CFUNCTYPE(C.c_int,P,C.c_char_p,U,U,C.c_int,U);rows={}
        def visit(_,id,logical,added,known,stored):
            rows[id.decode()]=(logical,added,known,stored);return 0
        cb=visitor(visit);api=self.lib.fs_snapshot_versions
        api.argtypes=[C.c_char_p,visitor,P,P]
        (self.app/'x').write_bytes(b'123');self.capture()
        self.assertEqual(api(os.fsencode(self.db),cb,None,None),0)
        self.assertEqual(rows[self.v],(3,3,1,3))
        p=self.db/self.v/'summary';p.chmod(0o600)
        # v1 had no representation field; it was raw-only.
        v1=b'FSSUM01'+bytes([0])+p.read_bytes()[8:40]
        p.write_bytes(v1+hashlib.sha256(self.v.encode()+(self.db/self.v/'seal').read_bytes()+v1).digest())
        self.assertEqual(api(os.fsencode(self.db),cb,None,None),0)
        self.assertEqual(rows[self.v],(3,3,1,3))
        p.write_bytes(b'broken')
        self.assertNotEqual(api(os.fsencode(self.db),cb,None,None),0)
        p.unlink();self.assertEqual(api(os.fsencode(self.db),cb,None,None),0)
        self.assertEqual(rows[self.v],(3,0,0,0))
    def test_reader_lease_blocks_delete(self):
        (self.app/'a').write_bytes(os.urandom(BLOCK+200));self.capture()
        first=threading.Event();release=threading.Event()
        def progress(*_):
            first.set();release.wait(5)
        cb=PROGRESS(progress)
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
            a=pool.submit(self.runop,RESTORE,self.v,self.out,progress=cb)
            self.assertTrue(first.wait(3))
            b=pool.submit(self.runop,DELETE,self.v)
            time.sleep(.12);self.assertFalse(b.done());release.set()
            a.result();b.result()
        self.assertEqual(files(self.out/self.app.name),files(self.app))
    @unittest.skipUnless(hasattr(os,'setxattr'),'xattr setter unavailable')
    def test_unsupported_xattr_preserves_source(self):
        p=self.app/'a';p.write_bytes(b'has data fork plus another attribute')
        os.setxattr(p,'user.snap.fixture',b'test')
        with self.assertRaises(OSError):self.capture()
        self.assertEqual(os.getxattr(p,'user.snap.fixture'),b'test')
        self.assertFalse((self.db/self.v).exists())
if __name__=='__main__': unittest.main(verbosity=2)
