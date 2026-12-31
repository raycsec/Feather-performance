"""Real verified store + Swift UI projection, synthetic formats only. No signing identities."""
import ctypes as C
import errno
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / 'Tests/Snapshots'))
from test_snapshots import BLOCK, P, U, Stats, call, lib_at, new, VALIDATE
from test_import_sink import Sink, Writer

SOURCES = ROOT / 'Feather'
SNAP = SOURCES / 'Backend/Snapshots/FeatherSnapshot'
PRESENCE = SOURCES / 'Utilities/SignaturePresence/FPSignaturePresence'
APPLE = sys.platform == 'darwin'
CH = C.c_char_p
READ = C.CFUNCTYPE(C.c_int, P, U, P, C.c_size_t)
APP = 'Sample.app'
SIG_AT = 48 * BLOCK + 123

def be(*n): return struct.pack('>' + 'I'*len(n), *n)
def thin(commands, size): return struct.pack('<8I',0xfeedfacf,0x100000c,0,2,commands,size,0,0)
def example(offset):
    cd = be(0xfade0c02,44) + bytes(36)
    cms = be(0xfade0b01,9) + b'x'  # format cue only, NOT a valid identity
    blob = be(0xfade0cc0,28+len(cd)+len(cms),2,0,28,0x10000,28+len(cd)) + cd + cms
    return thin(1,16) + struct.pack('<4I',0x1d,16,offset,len(blob)), blob

def icon(pad=0,width=1):
    def chunk(tag, data):
        return be(len(data))+tag+data+be(zlib.crc32(tag+data) & 0xffffffff)
    text = chunk(b'tEXt', b'Caption\0'+b'x'*pad) if pad else b''
    return (b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',be(width,1)+bytes([8,6,0,0,0]))+
            text+chunk(b'IDAT',zlib.compress(bytes(1+4*width)))+chunk(b'IEND',b''))

def metadata(stem='Icon'):
    return plistlib.dumps({'CFBundleIdentifier':'org.example.fixture','CFBundleExecutable':'Large',
        'CFBundleIcons':{'CFBundlePrimaryIcon':{'CFBundleIconFiles':[stem]}}},fmt=plistlib.FMT_BINARY)

class Projection(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        w = Path(tmp.name)
        cc = ['cc','-std=gnu11','-O2','-fPIC','-Wall','-Wextra','-Werror']
        libs = ['-lz'] + ([] if APPLE else ['-lcrypto'])
        objects = []
        for src in [SNAP,PRESENCE]:
            obj = w / (src.name+'.o')
            subprocess.run([*cc,'-c',src.with_suffix('.c'),'-o',obj], check=True)
            objects += [obj]
        so = w/'store.so'
        subprocess.run([*cc,'-dynamiclib' if APPLE else '-shared',*objects,*libs,'-o',so],check=True)
        cls.lib = lib_at(so)
        header = w/'bridge.h'
        header.write_text(''.join('#include "'+str(s.with_suffix('.h'))+'"\n' for s in [SNAP,PRESENCE]))
        cls.helper = w/'project'
        subprocess.run([os.environ.get('SWIFTC','swiftc'),'-swift-version','5','-parse-as-library',
            '-module-cache-path',w/'modules','-import-objc-header',header,
            SOURCES/'Backend/Transfers/InboxProjectionWitness.swift', SOURCES/'Backend/Library/SnapshotProjection.swift', SOURCES/'Backend/Library/LibrarySignatureEvidence.swift', HERE/'Project.swift',*objects,*libs,
            '-o',cls.helper],check=True)
        cls.lib.fs_snapshot_capture_policy.argtypes=[CH,CH,CH,C.c_int,P,P,P,C.POINTER(Stats)]
        cls.lib.fs_snapshot_read_range.argtypes=[CH,CH,CH,CH,U,P,C.c_size_t,P,P]
        cls.lib.fs_snapshot_import_begin.argtypes=[CH,CH,U,U,C.c_int,P,P,P,C.POINTER(P)]
        cls.lib.fs_snapshot_import_sink.argtypes=[]
        cls.lib.fs_snapshot_import_sink.restype=C.POINTER(Sink)
        cls.lib.fs_snapshot_import_commit.argtypes=[C.POINTER(P),C.POINTER(Stats)]
        cls.lib.fs_snapshot_import_abort.argtypes=[C.POINTER(P)]
        cls.lib.fp_probe_signature.argtypes=[U,READ,P]

    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.work=Path(t.name);self.store=self.work/'store';self.v=new();self.app=self.work/APP
        self.target=self.work/'ui'/'row'
    def capture(self):
        s=Stats()
        self.assertEqual(self.lib.fs_snapshot_capture_policy(bytes(self.store),self.v.encode(),
            bytes(self.app),0,None,None,None,C.byref(s)),0)
        self.assertEqual(call(self.lib,VALIDATE,self.store,self.v).seal,s.seal)
        self.g=s.seal
        shutil.rmtree(self.app)  # Only CAS can satisfy any subsequent reads.
    def runproject(self, gen=None,cancel=False):
        result=subprocess.check_output([self.helper,self.store,self.v,APP,(gen or self.g).decode(),self.target,
            'cancel' if cancel else 'run'],text=True).strip()
        self.assertFalse(list(self.target.parent.glob('.metadata-*')))
        if result!='published' and result!='NSPOSIXErrorDomain:'+str(errno.EEXIST): self.assertFalse(self.target.exists())
        return result
    def large(self):
        self.app.mkdir();(self.app/'Info.plist').write_bytes(metadata())
        header,self.blob=example(SIG_AT)
        with (self.app/'Large').open('wb') as f:
            f.write(header);f.seek(BLOCK*4);f.write(b'K'*BLOCK);f.seek(SIG_AT);f.write(self.blob)
        self.first=header+bytes(BLOCK-len(header))
        (self.app/'embedded.mobileprovision').write_bytes(b'synthetic')
        (self.app/'_CodeSignature').mkdir();(self.app/'_CodeSignature/CodeResources').write_bytes(b'synthetic')
    def window(self,offset,n):
        b=C.create_string_buffer(b'Q'*n,n)
        rc=self.lib.fs_snapshot_read_range(bytes(self.store),self.v.encode(),self.g,b'Large',offset,b,n,None,None)
        return rc,b.raw
    def object(self,raw):
        key=hashlib.sha256(raw).hexdigest()
        return self.store/'objects'/('0'+key[:1])/key

    def test_projection_bounds_and_source_unchanged(self):
        self.large()
        # Preserve one supported PNG only: total cap across variants, bad dimensions, no symlinks/assets.
        approved=icon(1200000)
        (self.app/'Icon.png').write_bytes(approved);(self.app/'Icon@2x.png').write_bytes(icon(980000))
        (self.app/'Icon@3x.png').symlink_to('Large');(self.app/'Icon@2x~ipad.png').write_bytes(icon(width=1025))
        (self.app/'Assets.car').write_bytes(b'not an approved image')
        self.capture()
        self.assertEqual(self.runproject(),'published')
        display=self.target/APP
        self.assertEqual({p.name for p in display.iterdir()},{'Info.plist','Icon.png'})
        self.assertEqual((display/'Icon.png').read_bytes(),approved);self.assertEqual((display/'Info.plist').read_bytes(),metadata())
        self.assertEqual((self.target/'.candidate').read_bytes(),b'\1')
        self.assertEqual(self.runproject(),'NSPOSIXErrorDomain:'+str(errno.EEXIST))
        self.assertEqual(call(self.lib,VALIDATE,self.store,self.v).seal,self.g)
        print(f'{SIG_AT+len(self.blob):,} executable bytes → {sum(p.stat().st_size for p in display.iterdir()):,} preview bytes; no executable',flush=True)

    def test_receipt_witness_uses_real_sealed_metadata_and_detects_loss(self):
        self.large();self.capture()
        def verify(gen=None):
            return subprocess.check_output([self.helper,self.store,self.v,APP,(gen or self.g).decode(),self.target,'verify-publication'],text=True,timeout=30).strip()
        expected=plistlib.loads(metadata())['CFBundleIdentifier']
        self.assertNotEqual(verify(),expected)
        self.assertEqual(self.runproject(),'published')
        info=self.target/APP/'Info.plist'; original=info.read_bytes()
        self.assertEqual(verify(),expected)
        altered=bytearray(original);altered[-1]^=1;info.write_bytes(altered)
        self.assertNotEqual(verify(),expected)
        info.write_bytes(original)
        self.assertNotEqual(verify(b'0'*64),expected)
        self.assertEqual(verify(),expected)

    def test_atomic_verified_ranges_and_corrupt_data(self):
        self.large();self.capture()
        self.assertEqual(self.window(4*BLOCK-17,40),(0,bytes(17)+b'K'*23))
        self.assertEqual(self.window(SIG_AT,len(self.blob)),(0,self.blob))
        for offset,n,err in [(SIG_AT+len(self.blob),7,errno.ERANGE),(0,65537,errno.EINVAL)]:
            self.assertEqual(self.window(offset,n),(err,b'Q'*n))
        # Deliberate local damage to generated test store, NOT to a real user source.
        for source,touched in [(b'K'*BLOCK,False),(self.first,True)]:
            obj=self.object(source);self.assertEqual(obj.read_bytes(),source)
            obj.chmod(0o600);obj.write_bytes(b'!'+source[1:]);obj.chmod(0o400)
            with self.assertRaises(OSError): call(self.lib,VALIDATE,self.store,self.v)
            if touched:
                self.assertEqual(self.window(BLOCK-6,30),(errno.EBADMSG,b'Q'*30))
                self.assertEqual(self.runproject(),'NSPOSIXErrorDomain:'+str(errno.EBADMSG))
            else:
                self.assertEqual(self.window(SIG_AT,len(self.blob)),(0,self.blob))
                self.assertEqual(self.runproject(),'published');shutil.rmtree(self.target)
            obj.chmod(0o600);obj.write_bytes(source);obj.chmod(0o400)
        self.assertEqual(call(self.lib,VALIDATE,self.store,self.v).seal,self.g)
        self.assertEqual(self.runproject(gen=b'0'*64),'NSPOSIXErrorDomain:'+str(errno.ESTALE))
        self.assertEqual(self.runproject(cancel=True),'cancelled')

    def test_manifest_damage_discards_provisional_range(self):
        self.large();self.capture()
        self.assertEqual(self.window(SIG_AT,4),(0,self.blob[:4]))
        manifest=self.store/self.v/'manifest'
        raw=manifest.read_bytes()
        # The sealed recipe contains the canonical digest of our non-overlapping block.
        key=hashlib.sha256(b'K'*BLOCK).digest()
        self.assertIn(key,raw);pos=raw.index(key)
        manifest.chmod(0o600)
        with manifest.open('r+b') as f: f.seek(pos);f.write(bytes([key[0]^1]))
        self.assertEqual(self.window(SIG_AT,4),(errno.EBADMSG,b'Q'*4))
        self.assertEqual(self.runproject(),'NSPOSIXErrorDomain:'+str(errno.EBADMSG))

    def test_transaction_has_no_source_application_tree(self):
        # A real import transaction feeds a sealed version without ever creating Sample.app.
        head,blob=example(48)
        # Structural ad hoc shape (CodeDirectory, no CMS slot). The existing probe
        # intentionally returns the same not-candidate result as no signature command.
        cd = be(0xfade0c02,44) + bytes(36)
        adhoc_blob = be(0xfade0cc0,20+len(cd),1,0,20) + cd
        adhoc = thin(1,16) + struct.pack('<4I',0x1d,16,48,len(adhoc_blob)) + adhoc_blob
        for exe,profile,expected,hint,code in [(head+blob,True,'published',True,None),(head+blob,False,'published',False,2),
                (thin(0,0),True,'published',False,3),(adhoc,True,'published',False,3),(b'unknown format',True,'inspect',False,None)]:
            self.v=new()
            fs={'Info.plist':metadata(),'Large':exe,'_CodeSignature/CodeResources':b'example'}
            if profile: fs['embedded.mobileprovision']=b'fixture'
            tx=Writer(self.lib,self.store,self.v,sum(map(len,fs.values())),len(fs)+2)
            self.addCleanup(tx.abort);self.assertEqual(tx.dir(APP),0)
            for key in sorted(fs,key=str.lower):
                if key.startswith('_CodeSignature/'):self.assertEqual(tx.dir(APP+'/_CodeSignature'),0)
                self.assertEqual(tx.file(APP+'/'+key,fs[key]),0)
            rc,s=tx.commit();self.assertEqual(rc,0);self.g=s.seal
            self.assertFalse(list(self.work.rglob('*.app')))
            self.assertEqual(self.runproject(),expected)
            self.assertEqual((self.target/'.candidate').exists(),hint)
            evidence = self.target/'Feather-signature-evidence-v1'
            self.assertEqual(evidence.read_bytes() if evidence.exists() else None, bytes([code]) if code else None)
            if self.target.exists():shutil.rmtree(self.target)

    def test_display_evidence_is_never_install_authority(self):
        self.target.mkdir(parents=True, exist_ok=True)
        def show(has_hint=False):
            return int(subprocess.check_output([self.helper, 'display', self.target, 'positive' if has_hint else 'no']))
        f = self.target/'Feather-signature-evidence-v1'
        self.assertEqual(show(),0)  # old version or never inspected
        self.assertEqual(show(True),1)  # uses ONLY the separately verified private hint
        for code in (2,3,4):
            f.write_bytes(bytes([code]))
            self.assertEqual(show(),code)
            self.assertEqual(show(True),0)  # contradictory evidence: unknown
        for content in [bytes([1]), bytes([5]), b'', bytes([3,0])]:
            f.write_bytes(content)
            self.assertEqual(show(),0)
        f.unlink()
        other = self.target/'other'
        other.write_bytes(bytes([3])); f.symlink_to(other)
        self.assertEqual(show(),0); f.unlink()
        os.link(other,f)
        self.assertEqual(show(),0)

    def test_incomplete_resources_have_no_candidate(self):
        self.large()
        (self.app/'_CodeSignature/CodeResources').unlink()
        self.capture()
        self.assertEqual(self.runproject(), 'published')
        self.assertFalse((self.target/'.candidate').exists())
        self.assertEqual((self.target/'Feather-signature-evidence-v1').read_bytes(), bytes([4]))

    def test_only_consumable_icons_are_fetched_with_one_total_budget(self):
        self.app.mkdir();(self.app/'Large').write_bytes(thin(0,0))
        (self.app/'Info.plist').write_bytes(metadata())
        (self.app/'Icon.png').write_bytes(icon(1200000,width=1025))  # over decoded dimension bound
        (self.app/'Icon@2x.png').write_bytes(icon(985000))  # small enough alone, but over remaining budget
        (self.app/'Icon@3x.png').symlink_to('Icon@2x.png')
        good=icon()
        (self.app/'Icon@2x~ipad.png').write_bytes(good)
        (self.app/'Icon~ipad.png').write_bytes(good)
        self.capture();self.assertEqual(self.runproject(),'published')
        display=self.target/APP
        self.assertEqual({p.name for p in display.iterdir()},{'Info.plist','Icon@2x~ipad.png'})
        self.assertEqual((display/'Icon@2x~ipad.png').read_bytes(),good)
        self.assertFalse((self.target/'.candidate').exists())

    def test_reject_oversized_metadata(self):
        self.app.mkdir();(self.app/'Large').write_bytes(thin(0,0))
        (self.app/'Info.plist').write_bytes(b'x'*(4*BLOCK+1))
        self.capture();self.assertEqual(self.runproject(),'invalid')

    @unittest.skipUnless(os.getenv('FEATHER_LARGE_PROJECTION_TEST')=='1','opt-in 4+ GiB sparse capture')
    def test_fat64_real_sparse_cas_and_swift_projection(self):
        base=(1<<32)+BLOCK;head,blob=example(SIG_AT);size=base+SIG_AT+len(blob)
        self.app.mkdir();(self.app/'Info.plist').write_bytes(metadata())
        with (self.app/'Large').open('wb') as f:
            f.write(be(0xcafebabf,1)+struct.pack('>IIQQII',0x100000c,0,base,size-base,12,0))
            f.seek(base);f.write(head);f.seek(base+SIG_AT);f.write(blob)
        (self.app/'embedded.mobileprovision').write_bytes(b'synthetic')
        (self.app/'_CodeSignature').mkdir();(self.app/'_CodeSignature/CodeResources').write_bytes(b'synthetic')
        self.capture();self.assertEqual(self.window(base+SIG_AT,len(blob)),(0,blob))
        self.assertEqual(self.runproject(),'published')
        self.assertEqual((self.target/'.candidate').read_bytes(),b'\1')
        self.assertEqual([f.name for f in (self.target/APP).iterdir()],['Info.plist'])
        stored=sum(x.stat().st_size for x in (self.store/'objects').glob('*/*'))
        self.assertLess(stored,8*BLOCK)
        print(f'{size:,}-byte real sparse FAT64 → {stored:,} CAS payload bytes; Swift preview contains only Info.plist',flush=True)

    def test_fat64_virtual_executable_range_reads_above_4gib(self):
        # Synthesized callback records real production parser reads; no huge buffer.
        base=(1<<32)+BLOCK
        header,blob=example(SIG_AT);size=base+SIG_AT+len(blob)
        fat=be(0xcafebabf,1)+struct.pack('>IIQQII',0x100000c,0,base,size-base,12,0)
        segs={0:fat,base:header,base+SIG_AT:blob};reads=[]
        @READ
        def read(_,at,out,n):
            assert 0<n<=32768 and at+n<=size
            reads.append((at,n));C.memset(out,0,n)
            for start,data in segs.items():
                lo=max(at,start);hi=min(at+n,start+len(data))
                if hi>lo:C.memmove(out+lo-at,data[lo-start:hi-start],hi-lo)
            return 0
        self.assertEqual(self.lib.fp_probe_signature(size,read,None),1)
        self.assertTrue(any(at>2**32 for at,_ in reads));self.assertEqual(len(reads),3)
        print(f'{size:,}-byte virtual FAT64 → {len(reads)} windows, {sum(n for _,n in reads):,} bytes',flush=True)

if __name__=='__main__':unittest.main(verbosity=2)
