"""Actual CAS import transaction; ZIP ownership/CRC tests live with the producer."""
import contextlib
import concurrent.futures
import ctypes as C
import errno
import hashlib
import zlib
import os
from pathlib import Path
import tempfile
import time
import unittest
from test_snapshots import BLOCK, P, U, CANCEL, PROGRESS, Stats, build, call, RESTORE, VALIDATE, GC, DELETE, new

ENTRY=C.CFUNCTYPE(C.c_int,P,C.c_char_p,C.c_int,C.c_uint32,C.c_int64,U,C.c_char_p)
BYTES=C.CFUNCTYPE(C.c_int,P,P,C.c_size_t)
END=C.CFUNCTYPE(C.c_int,P)
class Sink(C.Structure):
    _fields_=[('entry',ENTRY),('bytes',BYTES),('end',END)]
class Writer:
    def __init__(self,lib,store,v,logical,count,cancel=None,progress=None):
        self.tx=P();self.lib=lib;self.sink=lib.fs_snapshot_import_sink().contents
        rc=lib.fs_snapshot_import_begin(bytes(store),v.encode(),logical,count,1,cancel,progress,None,C.byref(self.tx))
        if rc:raise OSError(rc,os.strerror(rc))
    def dir(self,p,mode=0o755):
        return self.sink.entry(self.tx,p.encode(),ord('D'),mode,1730000000,0,None)
    def beginfile(self,p,n):
        return self.sink.entry(self.tx,p.encode(),ord('F'),0o751,1730000001,n,None)
    def data(self,b):
        return self.sink.bytes(self.tx,b,len(b))
    def file(self,p,data):
        rc=self.beginfile(p,len(data))
        if rc:return rc
        for i in range(0,len(data),65539):
            rc=self.data(data[i:i+65539])
            if rc:return rc
        # A real producer must perform its CRC + exact-length check before .end
        return self.sink.end(self.tx)
    def commit(self):
        s=Stats();rc=self.lib.fs_snapshot_import_commit(C.byref(self.tx),C.byref(s));return rc,s
    def abort(self):
        return self.lib.fs_snapshot_import_abort(C.byref(self.tx))

class ImportSink(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        t=tempfile.TemporaryDirectory();cls.addClassCleanup(t.cleanup)
        probe=Path(t.name)/'clock.c'
        probe.write_text('#include <stdint.h>\nstatic uint64_t n=1700000000,space=UINT64_MAX;\nuint64_t fs_test_now(void){return n;} void fs_set_now(uint64_t v){n=v;}\nuint64_t fs_test_available_bytes(void){return space;} void fs_set_free(uint64_t v){space=v;}\n')
        cls.lib=build(Path(t.name)/'core.so',['-DFEATHER_SNAPSHOT_TEST_CLOCK','-DFEATHER_SNAPSHOT_TEST_CAPACITY',str(probe)])
        cls.lib.fs_set_now.argtypes=cls.lib.fs_set_free.argtypes=[U]
        cls.lib.fs_snapshot_import_checkpoint_enable.argtypes=[P,P,U,C.c_uint32]
        cls.lib.fs_snapshot_import_resume_member.argtypes=[P,U,C.c_uint32,C.POINTER(C.c_int)]
        cls.lib.fs_snapshot_checkpoint_info.argtypes=[C.c_char_p,P,C.POINTER(U)]
        cls.lib.fs_snapshot_checkpoint_discard.argtypes=[C.c_char_p,C.c_char_p]
        cls.lib.fs_snapshot_import_sink.argtypes=[];cls.lib.fs_snapshot_import_sink.restype=C.POINTER(Sink)
        cls.lib.fs_snapshot_import_begin.argtypes=[C.c_char_p,C.c_char_p,U,U,C.c_int,P,P,P,C.POINTER(P)]
        cls.lib.fs_snapshot_import_abort.argtypes=[C.POINTER(P)]
        cls.lib.fs_snapshot_import_commit.argtypes=[C.POINTER(P),C.POINTER(Stats)]
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup);self.root=Path(t.name);self.db=self.root/'store'
        self.lib.fs_set_now(1700000000);self.lib.fs_set_free((1<<64)-1)
    def test_direct_cross_package_delta_without_source_tree(self):
        original=os.urandom(BLOCK);info=b'own synthetic metadata';a,b=new(),new()
        for version,payload,name in [(a,original,'One'),(b,b'X'+original[1:-1]+b'Z','Two')]:
            app=name+'.app';tx=Writer(self.lib,self.db,version,len(info)+len(payload),5)
            self.addCleanup(tx.abort)
            self.assertEqual(tx.dir(app),0);self.assertEqual(tx.dir(app+'/Empty',0o711),0)
            self.assertEqual(tx.file(app+'/Info.plist',info),0);self.assertEqual(tx.dir(app+'/Media'),0)
            self.assertEqual(tx.file(app+'/Media/'+name,payload),0)
            self.assertFalse(list(self.root.rglob('*.app')));self.assertFalse((self.db/version).exists())
            rc,s=tx.commit();self.assertEqual(rc,0);self.assertFalse(tx.tx)
            self.assertEqual(s.entries,5);self.assertEqual(s.logical_bytes,len(info)+BLOCK)
            self.assertEqual(s.seal,call(self.lib,VALIDATE,self.db,version).seal)
            if version==b:self.assertEqual(s.new_payload_bytes,sum(x!=y for x,y in zip(original,payload)))
        call(self.lib,DELETE,self.db,a);dst=self.root/'out';dst.mkdir();call(self.lib,RESTORE,self.db,b,dst)
        exe=dst/'Two.app/Media/Two';self.assertEqual(exe.read_bytes(),b'X'+original[1:-1]+b'Z')
        self.assertEqual((exe.stat().st_mode&0o777,exe.stat().st_mtime_ns),(0o751,1730000001000000000))
        self.assertEqual((dst/'Two.app/Empty').stat().st_mode&0o777,0o711)
    def test_file_hash_boundaries_with_fragmented_input(self):
        txid=new();app='Edges.app'
        cases=[('A',b'a'*BLOCK),('B',b''),('C',b'c'*(BLOCK+1)),
               ('D',b'd'*(BLOCK-1)),('E',b''),('Info.plist',b'x')]
        tx=Writer(self.lib,self.db,txid,sum(len(data) for _,data in cases),len(cases)+1)
        self.addCleanup(tx.abort);self.assertEqual(tx.dir(app),0)
        for name,data in cases:self.assertEqual(tx.file(app+'/'+name,data),0)
        self.assertEqual(tx.commit()[0],0);self.assertEqual(call(self.lib,VALIDATE,self.db,txid).entries,len(cases)+1)
        dst=self.root/'dst';dst.mkdir();call(self.lib,RESTORE,self.db,txid,dst)
        for name,data in cases:self.assertEqual((dst/app/name).read_bytes(),data)

    def test_first_block_and_whole_file_digests_match_independent_hashes(self):
        # A multi-block fixture with distinct, noncompressible blocks and a
        # partial tail: applying a copied first-prefix state to a later block,
        # or accidentally finalizing the live file state, must break this.
        from test_snapshots import CAPTURE
        import random
        rng=random.Random(621719);parts=[rng.randbytes(BLOCK),rng.randbytes(BLOCK),rng.randbytes(97)]
        contents=b''.join(parts);info=b'metadata';a,b=new(),new()
        tx=Writer(self.lib,self.db,a,len(contents)+len(info),3)
        self.addCleanup(tx.abort);self.assertEqual(tx.dir('Sample.app'),0)
        self.assertEqual(tx.file('Sample.app/Info.plist',info),0)
        self.assertEqual(tx.file('Sample.app/Test',contents),0)
        self.assertEqual(tx.commit()[0],0)
        # Native source-tree capture uses an independent read loop.
        src=self.root/'Sample.app';src.mkdir();(src/'Test').write_bytes(contents);(src/'Info.plist').write_bytes(info)
        other=self.root/'tree-store';call(self.lib,CAPTURE,other,b,src)
        for store,version in ((self.db,a),(other,b)):
            for part in parts:
                key=hashlib.sha256(part).hexdigest()
                self.assertEqual((store/'objects'/f'{int(key[0],16):02x}'/key).read_bytes(),part)
            self.assertIn(hashlib.sha256(contents).digest(),(store/version/'manifest').read_bytes())
            call(self.lib,VALIDATE,store,version)
            dst=self.root/version;dst.mkdir();call(self.lib,RESTORE,store,version,dst)
            self.assertEqual((dst/'Sample.app'/'Test').read_bytes(),contents)

    def test_rejected_events_poison_transaction(self):
        app='Demo.app'
        for event in ('ancestor','duplicate','case','dot','unicode','prefix','oversize','underrun','uncounted','missinginfo','link','no_traverse'):
            with self.subTest(event=event), contextlib.ExitStack() as clean:
                v=new();t=Writer(self.lib,self.db,v,2,5);clean.callback(t.abort);self.assertEqual(t.dir(app),0)
                if event=='ancestor':rc=t.beginfile(app+'/missing/child',1)
                elif event=='duplicate' or event=='case':
                    self.assertEqual(t.file(app+'/A',b'x'),0);rc=t.file(app+('/A' if event=='duplicate' else '/a'),b'y')
                elif event=='dot':rc=t.dir(app+'/..')
                elif event=='unicode':
                    self.assertEqual(t.dir(app+'/é'),0) # a valid original spelling is accepted
                    rc=t.dir(app+'/e\u0301') # a canonical alias in the SAME parent must poison
                elif event=='prefix':
                    self.assertEqual(t.dir(app+'/a'),0);self.assertEqual(t.dir(app+'/b'),0);rc=t.file(app+'/a/c',b'y')
                elif event=='oversize':
                    self.assertEqual(t.beginfile(app+'/A',1),0);rc=t.data(b'xx')
                elif event=='underrun':
                    self.assertEqual(t.beginfile(app+'/A',2),0);self.assertEqual(t.data(b'x'),0);rc=t.sink.end(t.tx)
                elif event=='no_traverse':rc=t.dir(app+'/legal-but-read-only-no-traversal',0o400)
                elif event=='link':
                    rc=t.sink.entry(t.tx,(app+'/l').encode(),ord('L'),0o777,1,1,b'a')
                elif event=='missinginfo':self.assertEqual(t.file(app+'/NoInfo',b'xx'),0);rc=-1
                else:self.assertEqual(t.file(app+'/Info.plist',b'xx'),0);rc=-1
                self.assertNotEqual(rc,0);result,_=t.commit();self.assertNotEqual(result,0);self.assertFalse(t.tx)
                self.assertFalse((self.db/v).exists());self.assertFalse((self.db/'.stage').exists())
                self.assertFalse(list((self.db/'objects').glob('*/*')))
    def test_crc_abort_cancellation_and_crashed_writer(self):
        data=os.urandom(BLOCK+9)
        for cancelled in (False,True):
            flag=[False];cancel=CANCEL(lambda _:flag[0]);v=new();t=Writer(self.lib,self.db,v,len(data),2,cancel=cancel)
            self.assertEqual(t.dir('X.app'),0);self.assertEqual(t.beginfile('X.app/Info.plist',len(data)),0)
            self.assertEqual(t.data(data),0)
            if cancelled:
                flag[0]=True;self.assertEqual(t.sink.end(t.tx),errno.ECANCELED);flag[0]=False
                self.assertEqual(t.commit()[0],errno.ECANCELED)
            else:
                # Simulate a late ZIP CRC error after all bytes: no .end, never commit.
                self.assertEqual(t.abort(),0);self.assertEqual(t.abort(),0)
            self.assertFalse((self.db/v).exists());self.assertFalse(list((self.db/'objects').glob('*/*')))
        v=new();pid=os.fork()
        if not pid:
            t=Writer(self.lib,self.db,v,len(data),2);t.dir('X.app');t.beginfile('X.app/Info.plist',len(data));t.data(data);os._exit(33)
        _,status=os.waitpid(pid,0);self.assertEqual(os.waitstatus_to_exitcode(status),33)
        self.assertTrue((self.db/'.stage').exists());self.assertFalse((self.db/v).exists())
        call(self.lib,GC,self.db);self.assertFalse(list((self.db/'objects').glob('*/*')))
    def checkpoint_info(self):
        token=C.create_string_buffer(65);size=U()
        rc=self.lib.fs_snapshot_checkpoint_info(bytes(self.db),token,C.byref(size))
        return rc,token.value,size.value
    def checkpoint_job(self,data,key,crc,expected_hit=0):
        w=Writer(self.lib,self.db,new(),len(data)+1,3);self.addCleanup(w.abort)
        self.assertEqual(self.lib.fs_snapshot_import_checkpoint_enable(w.tx,key,123456,1),0)
        self.assertEqual(w.dir('A.app'),0);self.assertEqual(w.beginfile('A.app/Big',len(data)),0)
        hit=C.c_int()
        rc=self.lib.fs_snapshot_import_resume_member(w.tx,2,crc,C.byref(hit))
        self.assertEqual(hit.value,expected_hit);return w,rc
    def checkpoint_crash(self,data,key,crc,lost_uncommitted_ref=False):
        pid=os.fork()
        if not pid:
            try:
                w,rc=self.checkpoint_job(data,key,crc);assert rc==0 and w.data(data)==0 and w.sink.end(w.tx)==0
            except BaseException:os._exit(1)
            os._exit(44)
        _,status=os.waitpid(pid,0);self.assertEqual(os.waitstatus_to_exitcode(status),44)
        self.assertTrue((self.db/'.resume-v1'/'receipt').is_file())
        if lost_uncommitted_ref:
            # A hard power loss may have persisted the sealed checkpoint pin
            # but not the unpublished stage reference. Do not unlink canonical
            # just because its remaining link count happens to be three.
            for p in (self.db/'.stage'/'refs').iterdir():p.unlink()
        call(self.lib,GC,self.db) # previous process is gone: time for a different writer/GC
    def test_checkpoint_generation_locks_retention_and_targeted_reclamation(self):
        data=os.urandom(BLOCK)*8;key=hashlib.sha256(b'test source fingerprint').digest();crc=zlib.crc32(data)
        old=None
        for retire in ('manual','expiry','low_space'):
            self.lib.fs_set_now(1700000000);self.lib.fs_set_free((1<<64)-1)
            self.checkpoint_crash(data,key,crc,lost_uncommitted_ref=retire=='manual')
            rc,token,sz=self.checkpoint_info();self.assertEqual((rc,len(token),sz),(0,64,len(data)))
            if old:self.assertNotEqual(token,old)
            old=token
            self.assertEqual(self.lib.fs_snapshot_checkpoint_discard(bytes(self.db),b'0'*64),errno.ESTALE)
            if retire=='manual':
                other=Writer(self.lib,self.db,new(),1,2)
                try:
                    self.assertEqual(self.checkpoint_info()[0],errno.EBUSY)
                    self.assertEqual(self.lib.fs_snapshot_checkpoint_discard(bytes(self.db),token),errno.EBUSY)
                finally:self.assertEqual(other.abort(),0)
                self.assertEqual(self.lib.fs_snapshot_checkpoint_discard(bytes(self.db),token),0)
            elif retire=='expiry':
                self.lib.fs_set_now(1700000000+86400)
                # The next unrelated, ordinary writer retires the old slot
                # without waiting for the same source or a Settings visit.
                other=Writer(self.lib,self.db,new(),1,2);self.assertEqual(other.abort(),0)
                self.assertFalse((self.db/'.resume-v1').exists())
            else:self.lib.fs_set_free(36*BLOCK)
            self.assertEqual(self.checkpoint_info(),(0,b'',0))
            self.assertFalse(list((self.db/'objects').glob('*/*'))) # not accumulating discarded copies
    def test_checkpoint_crc_mode_and_corruption_are_not_trusted(self):
        data=os.urandom(BLOCK)*8;key=hashlib.sha256(b'test source fingerprint').digest();crc=zlib.crc32(data)
        w,rc=self.checkpoint_job(data,key,crc^1);self.assertEqual(rc,0)
        self.assertEqual(w.data(data),0);self.assertEqual(w.sink.end(w.tx),errno.EBADMSG)
        self.assertEqual(w.abort(),0);self.assertFalse((self.db/'.resume-v1').exists())
        self.checkpoint_crash(data,key,crc)
        # Same original hash/size/schema but producer using different entry CRC:
        # cannot silently accept the cached member, and normal abort clears it.
        w,rc=self.checkpoint_job(data,key,crc^1);self.assertEqual(rc,errno.EBADMSG);self.assertEqual(w.abort(),0)
        self.assertEqual(self.checkpoint_info(),(0,b'',0))
        self.checkpoint_crash(data,key,crc)
        obj=next((self.db/'objects').glob('*/*'));obj.chmod(0o600)
        with obj.open('r+b') as f:
            x=f.read(1);f.seek(0);f.write(bytes([x[0]^1]))
        obj.chmod(0o400)
        w,rc=self.checkpoint_job(data,key,crc);self.assertNotEqual(rc,0)
        self.assertNotEqual(w.commit()[0],0);self.assertTrue(obj.exists()) # no deletion of damaged canonical data
        self.assertFalse(any(len(p.name)==36 for p in self.db.iterdir()))
    def test_directory_descriptor_selects_the_original_child(self):
        parent=self.root/'library';parent.mkdir();app=parent/'A.app';app.mkdir();(app/'Info.plist').write_bytes(b'pinned')
        d=os.open(parent,os.O_RDONLY|os.O_DIRECTORY)
        try:
            parent.rename(self.root/'moved');parent.mkdir();(parent/'A.app').mkdir()
            (parent/'A.app/Info.plist').write_bytes(b'replacement at old pathname')
            capture=self.lib.fs_snapshot_capture_at;capture.argtypes=[C.c_char_p,C.c_char_p,C.c_int,C.c_char_p,C.c_int,P,P,P,C.POINTER(Stats)]
            s=Stats();v=new();self.assertEqual(capture(bytes(self.db),v.encode(),d,b'A.app',1,None,None,None,C.byref(s)),0)
            self.assertEqual(s.logical_bytes,6);self.assertEqual(capture(bytes(self.db),new().encode(),d,b'../A.app',1,None,None,None,C.byref(s)),errno.EINVAL)
            out=self.root/'restored';out.mkdir();call(self.lib,RESTORE,self.db,v,out)
            self.assertEqual((out/'A.app/Info.plist').read_bytes(),b'pinned')
            os.fstat(d)  # caller retains ownership
        finally:os.close(d)
    def test_writer_lock_cancellation_does_not_clean_another_stage(self):
        v=new();t=Writer(self.lib,self.db,v,1,2);self.addCleanup(t.abort);self.assertEqual(t.dir('X.app'),0)
        flag=[False];cancel=CANCEL(lambda _:flag[0])
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
            other=pool.submit(Writer,self.lib,self.db,new(),1,2,cancel)
            time.sleep(.1);self.assertFalse(other.done());flag[0]=True
            with self.assertRaises(OSError) as err:other.result(timeout=3)
            self.assertEqual(err.exception.errno,errno.ECANCELED)
        self.assertEqual(t.file('X.app/Info.plist',b'x'),0);self.assertEqual(t.commit()[0],0)
        self.assertTrue((self.db/v).exists())
if __name__=='__main__':unittest.main(verbosity=2)
