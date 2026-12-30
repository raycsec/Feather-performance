"""Actual CAS import transaction; ZIP ownership/CRC tests live with the producer."""
import concurrent.futures
import ctypes as C
import errno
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
        cls.lib=build(Path(t.name)/'core.so')
        cls.lib.fs_snapshot_import_sink.argtypes=[];cls.lib.fs_snapshot_import_sink.restype=C.POINTER(Sink)
        cls.lib.fs_snapshot_import_begin.argtypes=[C.c_char_p,C.c_char_p,U,U,C.c_int,P,P,P,C.POINTER(P)]
        cls.lib.fs_snapshot_import_abort.argtypes=[C.POINTER(P)]
        cls.lib.fs_snapshot_import_commit.argtypes=[C.POINTER(P),C.POINTER(Stats)]
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup);self.root=Path(t.name);self.db=self.root/'store'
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
    def test_rejected_events_poison_transaction(self):
        app='Demo.app'
        for event in ('ancestor','duplicate','case','dot','unicode','prefix','oversize','underrun','uncounted','missinginfo','link','no_traverse'):
            with self.subTest(event=event):
                v=new();t=Writer(self.lib,self.db,v,2,5);self.addCleanup(t.abort);self.assertEqual(t.dir(app),0)
                if event=='ancestor':rc=t.beginfile(app+'/missing/child',1)
                elif event=='duplicate' or event=='case':
                    self.assertEqual(t.file(app+'/A',b'x'),0);rc=t.file(app+('/A' if event=='duplicate' else '/a'),b'y')
                elif event=='dot':rc=t.dir(app+'/..')
                elif event=='unicode':rc=t.dir(app+'/é')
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
