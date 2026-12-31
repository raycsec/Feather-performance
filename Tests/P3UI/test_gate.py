"""Offline evidence for the observer/oracle, never a simulator pass or a device signer."""
import ctypes as C
from pathlib import Path
import os
import sqlite3
import struct
import tempfile
import unittest
import uuid

import gate as g
import product


class Observer(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.t=Path(t.name); self.work=self.t/'work';self.work.mkdir()
        self.shelf=self.t/'shelf';(self.shelf/'Documents').mkdir(parents=True)
        self.aut=self.t/'aut'; self.support=self.aut/'Library/Application Support'; self.support.mkdir(parents=True)
        # Linux exercises accepted Mach-O metadata shapes, NOT Apple's compile branch. The
        # formal UI can ONLY get its file bytes from a successful, actual xcrun build.
        header=lambda kind:struct.pack('<12I',0xfeedfacf,0x100000c,0,kind,1,16,0,0,0x25,16,0x100000,0x100000)
        (self.work/'Probe').write_bytes(header(2))
        (self.work/'QAProbe').write_bytes(header(6))
        g.seed(self.shelf,self.work)
        name='Keep Probe.app';self.keep=self.shelf/'Documents/P3 Keep'/name
        self.store=self.support/'FeatherBundleSnapshots-v1';self.v=str(uuid.uuid4())
    def test_sources_are_independent_and_tampering_is_rejected(self):
        before=g.baseline(self.shelf)
        self.assertEqual(len(before),2)
        self.assertIn('Keep Probe.app/Frameworks/QAProbe.framework/QAProbe',before['P3 Keep'])
        p=self.keep/'Origin.txt';p.chmod(0o644)
        with self.assertRaisesRegex(ValueError,'write bits'):g.baseline(self.shelf)
        p.write_bytes(b'changed');p.chmod(0o444)
        self.assertNotEqual(before,g.baseline(self.shelf))
        (self.keep/'Frameworks').chmod(0o755)
        (self.keep/'Frameworks/replaced').symlink_to(self.t)
        (self.keep/'Frameworks').chmod(0o555)
        with self.assertRaises(ValueError):g.baseline(self.shelf)
    def test_real_external_capture_and_observer_reject_wrong_row_or_corrupted_object(self):
        dirs=g.ROOT/'Feather'
        lib=g.snap.build(self.work/'writer.so',[str(dirs/'Backend/Snapshots/FSExternalAppCapture.c'),
                                                str(dirs/'Utilities/ExternalAppTree/FeatherExternalAppTree.c')])
        p=C.c_void_p()
        lib.fe_app_tree_select.argtypes=[C.c_char_p,C.POINTER(C.c_void_p),C.c_void_p,C.c_void_p]
        lib.fe_app_tree_name.argtypes=[C.c_void_p]; lib.fe_app_tree_name.restype=C.c_char_p
        lib.fe_app_tree_close.argtypes=[C.c_void_p]
        # The same native picker admission routine the app uses; the sole .app,
        # never its ordinary sibling, is the root admitted to CAS.
        self.assertEqual(lib.fe_app_tree_select(os.fsencode(self.keep.parent),C.byref(p),None,None),0)
        self.assertEqual(lib.fe_app_tree_name(p),os.fsencode(self.keep.name))
        try:
            lib.fs_snapshot_capture_external.argtypes=[C.c_char_p,C.c_char_p,C.c_void_p,C.c_int,C.c_void_p,C.c_void_p,C.c_void_p,C.POINTER(g.snap.Stats)]
            s=g.snap.Stats()
            self.assertEqual(lib.fs_snapshot_capture_external(os.fsencode(self.store),self.v.encode(),p,1,None,None,None,C.byref(s)),0)
        finally:lib.fe_app_tree_close(p)
        db=sqlite3.connect(self.support/'Feather.sqlite')
        try:
            db.execute('CREATE TABLE ZIMPORTED(ZUUID TEXT,ZIDENTIFIER TEXT,ZNAME TEXT)')
            db.execute('CREATE TABLE ZSIGNED(ZUUID TEXT)')
            db.execute('INSERT INTO ZIMPORTED VALUES(?,?,?)',(self.v,*reversed(g.CASES[1][1:])))
            db.commit()
            self.assertEqual(g.audit_rows(self.aut),(self.store,self.v))
            result=g.readback_and_compare(self.store,self.v,self.keep,self.work)
            self.assertEqual(s.logical_bytes,result['logicalBytes'])
            self.assertEqual(s.seal.decode(),result['manifestSHA256'])
            db.execute('INSERT INTO ZIMPORTED VALUES(?,?,?)',(str(uuid.uuid4()),g.CASES[0][2],g.CASES[0][1]));db.commit()
            with self.assertRaisesRegex(ValueError,'only the persistent'):g.audit_rows(self.aut)
            ob=next((self.store/'objects').glob('*/*')); ob.chmod(0o600); ob.write_bytes(b'untrusted change')
            d=self.t/'corruption';d.mkdir()
            with self.assertRaises(OSError):g.readback_and_compare(self.store,self.v,self.keep,d)
        finally:db.close()
    def test_landmark_alone_wrong_marker_or_two_apps_cannot_qualify(self):
        import errno, subprocess, sys
        cdir=g.ROOT/'Feather/Utilities/ExternalAppTree'
        so=self.work/'tree.so'
        subprocess.run(['cc','-O2','-fPIC','-dynamiclib' if sys.platform=='darwin' else '-shared',
                        str(cdir/'FeatherExternalAppTree.c'),'-o',so],check=True)
        lib=C.CDLL(str(so)); ptr=C.c_void_p()
        lib.fe_app_tree_select.argtypes=[C.c_char_p,C.POINTER(C.c_void_p),C.c_void_p,C.c_void_p]
        lib.fe_app_tree_name.argtypes=[C.c_void_p];lib.fe_app_tree_name.restype=C.c_char_p
        lib.fe_app_tree_close.argtypes=[C.c_void_p]
        def select(path): return lib.fe_app_tree_select(os.fsencode(path),C.byref(ptr),None,None)
        before=g.baseline(self.shelf)
        for parent,name,_ in g.CASES:
            d=self.shelf/'Documents'/parent
            self.assertEqual(select(d),0)
            try:self.assertEqual(lib.fe_app_tree_name(ptr),os.fsencode(name+'.app'))
            finally:lib.fe_app_tree_close(ptr)
            self.assertEqual(select(d/g.LANDMARKS[parent]),errno.ENOENT)
        self.assertEqual(before,g.baseline(self.shelf))
        d=self.keep.parent; d.chmod(0o755)
        (d/g.LANDMARKS['P3 Keep']).rename(d/g.LANDMARKS['P3 Once'])
        d.chmod(0o555)
        with self.assertRaisesRegex(ValueError,'wrong directory fixture children'):g.baseline(self.shelf)
        d.chmod(0o755);(d/'Unexpected.app').mkdir();d.chmod(0o555)
        self.assertEqual(select(d),errno.EEXIST)

    def test_scan_receipt_rejects_guessed_total_wrong_count_or_placeholder_history(self):
        import json
        folder=self.support/'FeatherOperations';folder.mkdir()
        file=folder/'jobs-v1.json'
        row={'presentationPurpose':'folderInspection','kind':'importApp','status':'succeeded','stage':'Inspecting app folder','unit':'items','current':8,'title':''}
        def save(x):file.write_text(json.dumps({'jobs':[dict(x) for _ in range(3)]}))
        save(row);self.assertEqual(g.inspect_receipts(self.aut,{8}),3)
        for change in ({'current':19},{'total':8},{'status':'interrupted'},{'title':'untrusted path'},{'presentationPurpose':'packagePreparation'}):
            save({**row,**change})
            with self.assertRaises(ValueError):g.inspect_receipts(self.aut,{8})

    def test_method_and_release_product_are_independent(self):
        summ=dict(passedTests=1,failedTests=0,skippedTests=0)
        n=dict(nodeType='Test Case',nodeIdentifier='FeatherSmoke/'+g.METHOD+'()',result='Passed')
        a=dict(testNodes=[n]);g.test_result(summ,a)
        with self.assertRaises(ValueError):g.test_result({**summ,'skippedTests':1},a)
        n['nodeIdentifier']='FeatherSmoke/testReleaseStorageAttributionAndPicker()'
        with self.assertRaises(ValueError):g.test_result(summ,a)
        app=self.t/'Feather.app';app.mkdir();(app/'Feather').write_bytes(b'fake unit fixture')
        before=product.image(app);(app/'nested').write_bytes(b'changed')
        self.assertNotEqual(before,product.image(app))


if __name__=='__main__':unittest.main()
