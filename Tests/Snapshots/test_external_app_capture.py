"""Real pinned-directory -> CAS transaction, generated payloads only."""
import ctypes as C
import errno
import json
import os
from pathlib import Path
import plistlib
import resource
import sys
import stat
import tempfile
import time
import unittest
from test_snapshots import build, call, new, P, U, PROGRESS, CANCEL, Stats, VALIDATE, RESTORE

ROOT = Path(__file__).resolve().parents[2]
SNAPSHOT = ROOT / "Feather/Backend/Snapshots"
TREE = ROOT / "Feather/Utilities/ExternalAppTree"

class ExternalCapture(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        t=tempfile.TemporaryDirectory();cls.addClassCleanup(t.cleanup)
        cls.lib=build(Path(t.name)/"external.so",[str(SNAPSHOT/"FSExternalAppCapture.c"),str(TREE/"FeatherExternalAppTree.c")])
        cls.lib.fe_app_tree_open.argtypes=[C.c_char_p,C.POINTER(P),P,P]
        cls.lib.fe_app_tree_close.argtypes=[P]
        cls.lib.fs_snapshot_capture_external.argtypes=[C.c_char_p,C.c_char_p,P,C.c_int,P,P,P,C.POINTER(Stats)]
    def setUp(self):
        t=tempfile.TemporaryDirectory(); self.addCleanup(t.cleanup);self.root=Path(t.name)
        self.app=self.root/"Test.app";self.app.mkdir();self.store=self.root/"store"
        self.info=plistlib.dumps({"CFBundleIdentifier":"test.synthetic","CFBundleExecutable":"Binary","CFBundlePackageType":"APPL"})
        (self.app/"Info.plist").write_bytes(self.info)
        exe=self.app/"Binary";exe.write_bytes(b"synthetic fixture only");exe.chmod(0o751)
        (self.app/"Nested").mkdir()
        (self.app/"Nested"/"Empty").touch()
    def pin(self):
        t=P(); self.assertEqual(self.lib.fe_app_tree_open(bytes(self.app),C.byref(t),None,None),0)
        self.addCleanup(self.lib.fe_app_tree_close,t)
        return t
    def capture(self,t,v,progress=None,cancel=None):
        stats=Stats()
        rc=self.lib.fs_snapshot_capture_external(bytes(self.store),v.encode(),t,0,cancel,progress,None,C.byref(stats))
        return rc,stats
    def test_fully_readonly_external_capture_can_be_restored_without_mutating_source(self):
        for f in self.app.rglob('*'):f.chmod(0o555 if f.is_dir() or f.name=='Binary' else 0o444)
        self.app.chmod(0o555)
        try:
            v=new();rc,stats=self.capture(self.pin(),v);self.assertEqual(rc,0)
            out=self.root/'out';out.mkdir();restored=call(self.lib,RESTORE,self.store,v,out)
            saved=out/self.app.name
            try:
                self.assertEqual(restored.seal,stats.seal)
                self.assertEqual(saved.stat().st_mode & 0o777,0o555)
                self.assertEqual((saved/'Nested').stat().st_mode & 0o777,0o555)
                self.assertEqual((saved/'Info.plist').stat().st_mode & 0o777,0o444)
                self.assertEqual((saved/'Info.plist').read_bytes(),self.info)
                self.assertFalse(list(out.glob('.fs-restore-*')))
                self.assertEqual(self.app.stat().st_mode & 0o777,0o555)
            finally:
                if saved.exists():saved.chmod(0o700);(saved/'Nested').chmod(0o700)
        finally:
            self.app.chmod(0o700);(self.app/'Nested').chmod(0o700)
    def test_metadata_restore_and_reuse(self):
        payload=self.app/"Natural.dat";payload.write_bytes(os.urandom(1024*1024+17))
        os.utime(payload,ns=(1700000000123456789,1700000000123456789))
        tree=self.pin();v=new();rc,a=self.capture(tree,v)
        self.assertEqual(rc,0);self.assertEqual(a.logical_bytes,len(self.info)+len(b"synthetic fixture only")+payload.stat().st_size)
        second=new();rc,b=self.capture(tree,second)
        self.assertEqual(rc,0);self.assertEqual(b.new_payload_bytes,0);self.assertEqual(b.new_stored_bytes,0)
        self.assertEqual(b.seal,call(self.lib,VALIDATE,self.store,second).seal)
        out=self.root/"out";out.mkdir();call(self.lib,RESTORE,self.store,second,out)
        restored=out/self.app.name
        for p in self.app.rglob("*"):
            q=restored/p.relative_to(self.app)
            self.assertEqual(p.stat().st_mtime_ns,q.stat().st_mtime_ns)
            self.assertEqual(stat.S_IMODE(p.stat().st_mode),stat.S_IMODE(q.stat().st_mode))
            if p.is_file():self.assertEqual(p.read_bytes(),q.read_bytes())
    def test_original_unicode_directory_and_resource_bytes(self):
        self.app=self.app.rename(self.root/'星光.app')
        folder=self.app/'日本語';folder.mkdir()
        for name in ('苹果.txt','e\u0301.txt','가.txt','Straße.txt'):
            (folder/name).write_bytes(name.encode())
        before=sorted(os.listdir(bytes(folder)));v=new()
        rc,stats=self.capture(self.pin(),v);self.assertEqual(rc,0)
        self.assertEqual(call(self.lib,VALIDATE,self.store,v).seal,stats.seal)
        out=self.root/'out';out.mkdir();call(self.lib,RESTORE,self.store,v,out)
        copy=out/self.app.name/folder.name
        self.assertEqual(sorted(os.listdir(bytes(copy))),before)
        for name in before:
            self.assertEqual((copy/os.fsdecode(name)).read_bytes(),(folder/os.fsdecode(name)).read_bytes())
        self.assertEqual(sorted(os.listdir(bytes(folder))),before)
    def test_mutation_rollback(self):
        p=self.app/"Big";p.write_bytes(os.urandom(3*1024*1024));tree=self.pin();v=new()
        changed=[]
        @PROGRESS
        def update(_,done,total):
            if not changed:
                (self.app/"Info.plist").write_bytes(b"changed")
                changed.append(True)
        rc,_=self.capture(tree,v,update)
        self.assertEqual(rc,errno.ESTALE);self.assertTrue(changed)
        self.assertFalse((self.store/v).exists());self.assertFalse((self.store/".stage").exists())
    def test_cancel_rollback(self):
        (self.app/"Big").write_bytes(os.urandom(2*1024*1024));tree=self.pin();v=new()
        stopping=[]
        @PROGRESS
        def update(_,done,total):stopping.append(True)
        @CANCEL
        def cancel(_):return bool(stopping)
        rc,_=self.capture(tree,v,update,cancel)
        self.assertEqual(rc,errno.ECANCELED);self.assertTrue(stopping)
        self.assertFalse((self.store/v).exists());self.assertFalse((self.store/".stage").exists())
    def test_changed_before_start(self):
        tree=self.pin();(self.app/"Info.plist").write_bytes(b"changed")
        self.assertEqual(self.capture(tree,new())[0],errno.ESTALE)
        self.assertFalse(self.store.exists())
    @unittest.skipUnless(os.getenv("FEATHER_DIRECTORY_LARGE")=="1","opt-in 20/30 GiB logical sparse source, no commercial content")
    def test_sparse_large_boundaries(self):
        p=self.app/"Huge";results=[]
        for gib in (20,30):
            with p.open("wb") as f:
                f.truncate(gib*1024**3)
                f.seek(-3,2);f.write(b"end")
            tree=self.pin();v=new();start=time.monotonic()
            samples=[]
            @PROGRESS
            def update(_,done,total):
                if not samples or done==total or done-samples[-1][0]>=1024**3:samples.append((done,total))
            rc,s=self.capture(tree,v,update)
            self.assertEqual(rc,0)
            self.assertEqual(s.logical_bytes,p.stat().st_size+len(self.info)+len(b"synthetic fixture only"))
            self.assertEqual(samples[-1],(s.logical_bytes,s.logical_bytes))
            # Distinguish actual filesystem block counts from historical CAS
            # representation lengths. Deduplicate links by inode before summing.
            inodes={}
            for node in [self.store,*self.store.rglob("*")]:
                st=node.lstat();inodes[(st.st_dev,st.st_ino)]=st.st_blocks*512
            peak=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss*(1 if sys.platform=="darwin" else 1024)
            result={"GiB":gib,"seconds":round(time.monotonic()-start,3),"logicalBytes":s.logical_bytes,
                    "newPayloadBytes":s.new_payload_bytes,"newStoredBytes":s.new_stored_bytes,
                    "sourceSparseFileAllocatedBytes":p.stat().st_blocks*512,
                    "CASAllocatedBytesAfterCommit":sum(inodes.values()),"HostPeakRSSBytes":peak}
            results.append(result)
        print(json.dumps(results))

if __name__=="__main__":unittest.main()
