"""Host-executed evidence tests. None represents iOS product acceptance."""
import copy, hashlib, json, os, re, sqlite3, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
from test_p14_circle import C, H, U, circle, ev
from test_targeted_provider import run as native
import importlib.util
D=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location("ordinary_control",D/"P14/ordinary_compare.py")
c=importlib.util.module_from_spec(spec);spec.loader.exec_module(c)
class Ordinary(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        # Force both spellings even on Linux: macOS commonly returns /var/...
        # to TemporaryDirectory while the published URL resolves to /private/var/...
        temp=Path(t.name).resolve(strict=True)
        backing=temp/"private"/"var";backing.mkdir(parents=True)
        prefix=temp/"var";prefix.symlink_to(backing,target_is_directory=True)
        self.data=prefix/"dev"/"data"
        root=self.data/"Containers/Data/Application"
        self.s=root/"publisher"; self.a=root/"app"; self.a.mkdir(parents=True)
        s=self.s/"Library/Application Support";s.mkdir(parents=True)
        self.note=s/"P14-export.json"
        self.dir=self.data/"Containers/Shared/AppGroup/synthetic/File Provider Storage"/c.FOLDER
        self.dir.mkdir(parents=True)
        self.good=self.dir/c.r.source_case()[1];c.r.gate.seed.fixture(self.good,["CI Local Fixture"])
        self.bad=self.dir/"Feather-QA-Broken.ipa";self.bad.write_bytes(c.r.BAD_BYTES);self.bad.chmod(0o444)
        self.record(self.dir)
    def record(self,p):
        self.note.write_text(json.dumps(dict(folder=c.FOLDER,destination=str(p))))
    def checkpub(self):return c.publication(self.data,self.s,self.a)
    def test_hash_and_identity_not_just_name(self):
        a=self.checkpub();self.assertEqual(a[0],self.dir.resolve(strict=True));self.assertEqual(len(a[1]),2)
        self.bad.chmod(0o644)
        with self.assertRaises(c.r.gate.native.Stop):self.checkpub()
        self.bad.chmod(0o444)
        new=self.dir/"replacement";new.write_bytes(self.bad.read_bytes());new.chmod(0o444);new.replace(self.bad)
        self.assertNotEqual(a,self.checkpub())
        self.bad.chmod(0o644);self.bad.write_bytes(b"x"*len(c.r.BAD_BYTES));self.bad.chmod(0o444)
        with self.assertRaises(c.r.gate.native.Stop):self.checkpub()
    def test_alias_above_device_root_preserves_both_file_identities(self):
        # The same two real files are reached through two distinct spellings.
        # Only aliases *above* the device root may differ. The existing test
        # below verifies that substituting a link inside the device fails.
        canonical=self.dir.resolve(strict=True)
        self.assertNotEqual(self.dir,canonical)
        self.assertTrue(self.dir.samefile(canonical))
        via_alias=self.checkpub()
        self.record(canonical)
        self.assertEqual(via_alias,c.publication(self.data.resolve(strict=True),
                          self.s.resolve(strict=True),self.a.resolve(strict=True)))
        self.assertEqual(via_alias[0],canonical)
        self.assertEqual(set(via_alias[1]),{self.good.name,self.bad.name})

    def test_nonexternal_linked_and_wrong_name_rejected(self):
        for base in [self.s/"Documents",self.a/"Documents",self.s.parent/"other"/"Documents",self.data.parent/"outside"]:
            folder=base/c.FOLDER;folder.mkdir(parents=True);self.record(folder)
            with self.assertRaises(c.r.Failure):self.checkpub()
        link=self.data/"link";link.symlink_to(self.dir.parent,target_is_directory=True);self.record(link/c.FOLDER)
        with self.assertRaises(c.r.Failure):self.checkpub()
        self.record(self.dir.parent)
        with self.assertRaises(c.r.Failure):self.checkpub()
    def test_nonregular_source_and_receipt_rejected(self):
        self.good.rename(self.dir/"moved");self.good.symlink_to(self.dir/"moved")
        with self.assertRaises(c.r.gate.native.Stop):self.checkpub()
        self.note.write_bytes(b"x"*4097)
        with self.assertRaises(c.r.Failure):self.checkpub()
    def test_before_and_after_cannot_change_in_place(self):
        a=self.checkpub();s=self.good.stat();os.utime(self.good,ns=(s.st_atime_ns,s.st_mtime_ns+10**9))
        self.assertNotEqual(a,self.checkpub())
    def post(self,before,report,owner=None,receiver=None):
        with patch.object(c.r,"container",side_effect=[owner or self.s,receiver or self.a]):
            c.verify_ordinary_source("dev",self.s,self.a,before,report)
    def test_postflight_records_success_without_paths(self):
        obs={};self.post(self.checkpub(),obs)
        self.assertEqual(obs,dict(publisherPathUnchanged=True,receiverPathUnchanged=True,
                                  sourceCheck="attested",snapshotDifferences=[]))
        self.assertNotIn(str(self.dir),json.dumps(obs))
    def test_container_change_not_reported_as_source_mutation(self):
        before=self.checkpub()
        for role in ("publisher","receiver"):
            alt=self.s.parent/(role+"-changed");alt.mkdir()
            obs={}
            with self.assertRaisesRegex(c.r.Failure,role+"-container-path-changed"):
                self.post(before,obs,**({"owner":alt} if role=="publisher" else {"receiver":alt}))
            self.assertEqual(obs[role+"PathUnchanged"],False)
            self.assertEqual(obs["sourceCheck"],"not-checked")
        # A lexical alias remains a failure exactly as in job 8; it is not
        # evidence of changed original bytes.
        obs={}
        with self.assertRaisesRegex(c.r.Failure,"receiver-container-path-changed"):
            self.post(before,obs,receiver=self.a.resolve(strict=True))
    def test_distinguishes_postflight_snapshot_changes(self):
        before=self.checkpub();old=self.good.stat()
        os.utime(self.good,ns=(old.st_atime_ns,old.st_mtime_ns+10**9));obs={}
        with self.assertRaisesRegex(c.r.Failure,"exported-source-snapshot-changed"):
            self.post(before,obs)
        self.assertEqual(obs["sourceCheck"],"attested")
        self.assertEqual(obs["snapshotDifferences"],["valid.mtimeNs"])
        new=self.dir/"replacement";new.write_bytes(self.bad.read_bytes());new.chmod(0o444)
        st=self.bad.stat();os.utime(new,ns=(st.st_atime_ns,st.st_mtime_ns));new.replace(self.bad)
        obs={}
        with self.assertRaisesRegex(c.r.Failure,"exported-source-snapshot-changed"):
            self.post(before,obs)
        self.assertEqual(obs["snapshotDifferences"],["valid.mtimeNs","negative.inode"])
    def test_content_corruption_is_not_metadata_only(self):
        before=self.checkpub();self.bad.chmod(0o644)
        self.bad.write_bytes(b"x"*len(c.r.BAD_BYTES));self.bad.chmod(0o444);obs={}
        with self.assertRaisesRegex(c.r.gate.native.Stop,"sourceMismatch"):
            self.post(before,obs)
        self.assertEqual(obs["sourceCheck"],"checking-negative")
        self.assertEqual(obs["statAtAttestFailure"],
                         dict(regular=True,oneLink=True,mode0444=True,sizeExpected=True))
        self.assertNotIn("snapshotDifferences",obs)
    def test_permissions_not_relaxed_by_diagnostics(self):
        before=self.checkpub();self.good.chmod(0o644);obs={}
        with self.assertRaisesRegex(c.r.gate.native.Stop,"sourceMismatch"):
            self.post(before,obs)
        self.assertEqual(obs["sourceCheck"],"checking-valid")
        self.assertFalse(obs["statAtAttestFailure"]["mode0444"])
        self.assertNotIn("snapshotDifferences",obs)
    def test_extra_probe_only_after_matching_real_navigation_failure(self):
        ctx=ev.context(C)
        stalled=[dict(step="shelfDidNotOpen",visible=dict(shelf=True,uniqueRoot=False,downloads=False,good=False,bad=False))]
        obj=dict(source=H,environment=ctx,buildStatus="passed",uiCommandStarted=True,result="failed",
            stage="external-picker-xctest-failed",lastUITestPhase="externalDownloadsMissing",
            externalFixture=dict(sourceSealedBeforeColdPicker=True,secondLaunchConfirmedAfterBuild=True),
            productRoute=stalled,standaloneAfterProductFailure=dict(status="not-demonstrated",route=stalled,importAttempted=False,productPass=False),
            firstTarget=dict(build=ev.BUILD,device=U),resumedTarget=dict(build=ev.BUILD,device=U))
        self.assertTrue(c.eligible(obj,ctx))
        for key,bad in dict(source="a"*40,environment={},buildStatus="running",uiCommandStarted=False,result="passed",
              stage="build-failed",lastUITestPhase="coldSingleResultMissing",externalFixture={},productRoute=[],
              standaloneAfterProductFailure={},resumedTarget=None).items():
            self.assertFalse(c.eligible(dict(obj,**{key:bad}),ctx),key)
    def test_wrong_native_case_or_control_cannot_pass(self):
        row=dict(nodeType='Test Case',nodeIdentifier='FeatherSmoke/'+c.EXPORT+'()',result='Passed')
        def invoke(method):
            with patch.object(c.r,"tool",side_effect=["","{}",json.dumps(dict(testNodes=[row]))]),patch.object(c.r.exact,"attest_summary",return_value={"osVersion":"27.3"}):
                return c.one_case("dev","spec",method,{},self.dir/"result",150)
        self.assertEqual(invoke(c.EXPORT),{"osVersion":"27.3"})
        with self.assertRaises(c.r.Failure):invoke(c.IMPORT)
    def test_successful_paired_diagnostic_does_not_clear_original_failure(self):
        with tempfile.TemporaryDirectory() as work:
            root=Path(work);(root/"start").write_text(str(circle.time.monotonic()))
            class Original(Exception): pass
            def original(derived,out,**kwargs):out.write_text('{"result":"failed"}');raise Original("original-failure")
            observed=[]
            def paired(derived,out,prior):observed.append(prior);return True
            with patch.dict(os.environ,C,clear=True),patch.object(circle,"BASE",root),patch.object(circle.rt,"execute"),patch.object(circle.subprocess,"check_output",side_effect=lambda a,**k:H if a[-1]=="HEAD" else circle.PARENT),patch.object(circle.subprocess,"run"),patch.object(circle.runpy,"run_path",side_effect=[{"run":original,"Failure":Original},{"eligible":lambda *a:True,"run":paired}]),patch.object(circle.signal,"setitimer"),patch.object(circle.signal,"signal"):
                with self.assertRaisesRegex(Original,"original-failure"):circle.run()
            self.assertEqual(observed,[{"result":"failed"}]);self.assertEqual(json.loads((root/circle.LANE).read_text())["state"],"failed")
    def test_share_the_same_product_evidence_not_synthetic_callbacks(self):
        src=(D/"PickerCase.swift").read_text()
        test=src.split("private func exerciseActualImport(navigate: () throws -> Void) {",1)[1]
        self.assertEqual(test.count("try navigate()"),3)
        for exact in ('open.tap(); markPickerStage("coldOneConfirmed")','count.label == "1 / 2"',
                      'guard visible(finished, 65), count.exists && count.label == "1 / 1"','app.terminate(); try launch()'):
            self.assertIn(exact,test)
        self.assertIn("exerciseActualImport(navigate: {try self.showExternalFiles()})",src)
        self.assertIn("exerciseActualImport(navigate: {try self.showOrdinaryFiles()})",src)
        pub=(D/"OrdinaryExport.m").read_text()
        self.assertIn("initForExportingURLs:@[folder] asCopy:YES",pub)
        self.assertIn("startAccessingSecurityScopedResource",pub)
        self.assertNotIn("OrdinaryExport", (D.parents[1]/"Feather.xcodeproj/project.pbxproj").read_text())

if __name__=="__main__":unittest.main()
