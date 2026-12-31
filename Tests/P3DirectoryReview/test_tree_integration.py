"""Independent host test of the production external-tree ABI (no Apple SDK)."""
import ctypes as c
import errno
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from fixture import generate, evidence, freeze

NULL = None
class Stats(c.Structure):
    _fields_ = [("logical_bytes", c.c_uint64), ("clone_bytes", c.c_uint64),
                ("copied_bytes", c.c_uint64), ("same_volume", c.c_int)]
Cancel = c.CFUNCTYPE(c.c_int, c.c_void_p)
Progress = c.CFUNCTYPE(None, c.c_void_p, c.c_int64, c.c_int64)
root = Path(__file__).resolve().parents[2]
csource = root / "Feather/Utilities/ExternalAppTree/FeatherExternalAppTree.c"

class TreeReview(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory()
        output = Path(cls.build.name) / "app-tree.so"
        subprocess.run([os.environ.get("CC", "cc"), "-shared", "-fPIC", "-O2",
                        str(csource), "-o", str(output)], check=True)
        cls.lib = l = c.CDLL(str(output))
        l.fe_app_tree_open.argtypes = [c.c_char_p, c.POINTER(c.c_void_p), c.c_void_p, c.c_void_p]
        l.fe_app_tree_close.argtypes = [c.c_void_p]
        l.fe_app_tree_validate.argtypes = [c.c_void_p, c.c_void_p, c.c_void_p]
        l.fe_app_tree_bytes.argtypes = [c.c_void_p]
        l.fe_app_tree_bytes.restype = c.c_uint64
        l.fe_app_tree_stage.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p, c.c_uint64,
                                        c.c_void_p, c.c_void_p, c.c_void_p, c.POINTER(Stats)]
    @classmethod
    def tearDownClass(cls):
        cls.build.cleanup()
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.app = generate(Path(self.tmp.name) / "input")
        self.out = Path(self.tmp.name) / "owned"
        self.out.mkdir(mode=0o700)
        self.tree = c.c_void_p()
    def open(self):
        self.assertEqual(self.lib.fe_app_tree_open(os.fsencode(self.app), c.byref(self.tree), NULL, NULL), 0)
        self.addCleanup(self.lib.fe_app_tree_close, self.tree)
    def stage(self, budget, cancel=None, progress=None):
        stats = Stats()
        rc = self.lib.fe_app_tree_stage(self.tree, os.fsencode(self.out), b"Isolated.app",
                                        budget, cancel, progress, NULL, c.byref(stats))
        return rc, stats
    def test_staged_bytes_distinct_inode_and_source_unchanged(self):
        freeze(self.app)
        try:
            before = evidence(self.app)
            self.open()
            samples = []
            @Progress
            def progress(_, done, total):
                samples.append((done, total))
            rc, stats = self.stage(self.lib.fe_app_tree_bytes(self.tree), progress=progress)
            self.assertEqual(rc, 0)
            self.assertEqual(stats.logical_bytes, stats.clone_bytes + stats.copied_bytes)
            self.assertEqual(samples[0], (0, stats.logical_bytes))
            self.assertEqual(samples[-1], (stats.logical_bytes, stats.logical_bytes))
            self.assertEqual(samples, sorted(samples))
            staged = self.out / "Isolated.app"
            with (staged / "Resources/Repeat-1.bin").open("r+b") as f:
                f.write(b"changed")
            self.assertNotEqual((staged / "Resources/Repeat-1.bin").stat().st_ino,
                                (self.app / "Resources/Repeat-1.bin").stat().st_ino)
            self.assertEqual(before, evidence(self.app))
        finally:
            for d, _, _ in os.walk(self.app):
                Path(d).chmod(0o700)
    def test_unrepresentable_member_names_are_distinct_from_bad_app_selection(self):
        for leaf in ("alias:resource", "trailing.", "zero\u200dwidth", "line\u0085end"):
            with self.subTest(leaf=leaf):
                f=self.app/leaf;f.write_text("owned");t=c.c_void_p()
                try:
                    self.assertEqual(self.lib.fe_app_tree_open(os.fsencode(self.app),c.byref(t),NULL,NULL),errno.EILSEQ)
                    self.assertFalse(t.value)
                finally: f.unlink()
        p=self.app/"Resources"/"REPEAT-1.BIN"
        if not p.exists(): # case-sensitive fixture filesystem
            p.write_bytes(b"conflicting spelling");t=c.c_void_p()
            self.assertEqual(self.lib.fe_app_tree_open(os.fsencode(self.app),c.byref(t),NULL,NULL),errno.EILSEQ)
            self.assertFalse(t.value)

    def test_job_cancellation_during_folder_generation_validation(self):
        for i in range(40): (self.app/f"sample-{i}").write_bytes(b"original")
        self.open(); ticks=[]
        @Cancel
        def stop(_):
            ticks.append(1); return int(len(ticks)>=12)
        self.assertEqual(self.lib.fe_app_tree_validate(self.tree,stop,NULL),errno.ECANCELED)
        self.assertEqual(len(ticks),12)
        self.assertEqual(self.lib.fe_app_tree_validate(self.tree,NULL,NULL),0)
        source=(root/'Feather/Utilities/ExternalApp/ExternalAppSource.swift').read_text()
        run=(root/'Feather/Backend/ExternalRun/ExternalRun.swift').read_text()
        self.assertIn('if rc == ECANCELED { throw CancellationError() }',source)
        self.assertNotIn('try source.validate()',run)
        self.assertGreaterEqual(run.count('try source.validate(signal:signal)'),4)

    def test_original_unicode_names_and_canonical_sibling_collisions(self):
        for name in ("场景.txt", "音声.txt", "école.txt", "Straße", "가", "A\u0315\u0300", "𠀀.txt"):
            (self.app/name).write_text("original")
        self.open()
        rc,_=self.stage(self.lib.fe_app_tree_bytes(self.tree));self.assertEqual(rc,0)
        self.assertEqual(set(os.listdir(os.fsencode(self.app))),set(os.listdir(os.fsencode(self.out/"Isolated.app"))))
        for alias in ("E\u0301COLE.TXT", "STRASSE", "가", "à\u0315"):
            f=self.app/alias
            if f.exists(): continue  # APFS may not permit constructing this pair.
            f.write_text("collision"); t=c.c_void_p()
            try:
                self.assertEqual(self.lib.fe_app_tree_open(os.fsencode(self.app),c.byref(t),NULL,NULL),errno.EILSEQ)
                self.assertFalse(t.value)
            finally: f.unlink()

    def test_inspection_reports_only_real_admitted_entries_without_denominator(self):
        for i in range(257): (self.app/f"item-{i}").write_text("owned")
        lib=self.lib
        lib.fe_app_tree_select_reporting.argtypes=[c.c_char_p,c.POINTER(c.c_void_p),c.c_void_p,c.c_void_p,c.c_void_p]
        lib.fe_app_tree_count.argtypes=[c.c_void_p];lib.fe_app_tree_count.restype=c.c_uint64
        expected=1+len(list(self.app.rglob('*')))
        for locator in (self.app,self.app.parent):
            with self.subTest(locator=locator.name):
                observed=[];tree=c.c_void_p()
                @Progress
                def report(_,n,total):observed.append((n,total))
                self.assertEqual(lib.fe_app_tree_select_reporting(os.fsencode(locator),c.byref(tree),None,report,None),0)
                try:
                    self.assertEqual(lib.fe_app_tree_count(tree),expected)
                    self.assertEqual(observed[0],(1,-1));self.assertEqual(observed[-1],(expected,-1))
                    self.assertTrue(all(b[0]>a[0] and b[1]==-1 for a,b in zip(observed,observed[1:])))
                    self.assertLessEqual(len(observed),2+expected//64)
                finally:lib.fe_app_tree_close(tree)
        delivered=[]
        @Progress
        def report(_,n,total): delivered.append(n)
        @Cancel
        def stop(_): return bool(delivered and delivered[-1]>=64)
        tree=c.c_void_p()
        self.assertEqual(lib.fe_app_tree_select_reporting(os.fsencode(self.app),c.byref(tree),stop,report,None),errno.ECANCELED)
        self.assertFalse(tree.value);self.assertEqual(delivered,[1,64])

    def test_source_changed_after_pin(self):
        self.open()
        (self.app / "Resources/Repeat-1.bin").write_bytes(b"changed")
        self.assertNotEqual(self.lib.fe_app_tree_validate(self.tree, NULL, NULL), 0)
        rc, _ = self.stage(1 << 30)
        self.assertNotEqual(rc, 0)
        self.assertEqual(list(self.out.iterdir()), [])
    def test_root_replaced_after_pin(self):
        self.open()
        self.app.rename(self.app.with_name("moved.app"))
        self.app.mkdir()
        self.assertNotEqual(self.lib.fe_app_tree_validate(self.tree, NULL, NULL), 0)
        rc, _ = self.stage(1 << 30)
        self.assertNotEqual(rc, 0)
        self.assertEqual(list(self.out.iterdir()), [])
    def test_cancel_during_staging_leaves_no_tree(self):
        before = evidence(self.app)
        self.open()
        stop = False
        @Cancel
        def cancel(_):
            return int(stop)
        @Progress
        def progress(_, done, total):
            nonlocal stop
            if done > 0:
                stop = True
        rc, _ = self.stage(1 << 30, cancel=cancel, progress=progress)
        self.assertEqual(rc, errno.ECANCELED)
        self.assertEqual(list(self.out.iterdir()), [])
        self.assertEqual(before, evidence(self.app))

if __name__ == "__main__":
    unittest.main()
