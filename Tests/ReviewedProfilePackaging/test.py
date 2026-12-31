"""Use only inert fixtures in fresh private directories; never sign or install them."""
import copy, hashlib, os, pathlib, plistlib, subprocess, sys, tempfile, unittest
P=pathlib.Path
probe=P(sys.argv.pop(1)).resolve()
TARGET="org.example.packagefixture"
PREFIX="FIXTURE123"
TEAM="OTHERID123"
IDENTITY=PREFIX+"."+TARGET
DEFAULT={"application-identifier":IDENTITY,"com.apple.developer.team-identifier":TEAM,"keychain-access-groups":[IDENTITY],"get-task-allow":False}
class Packaging(unittest.TestCase):
    def setUp(self):
        td=tempfile.TemporaryDirectory(); self.addCleanup(td.cleanup)
        self.w=P(td.name); self.app=self.w/"Only.app"; self.mkapp(self.app,TARGET)
        self.dest=self.app/"embedded.mobileprovision"
        self.raw=self.w/"opaque-test-data"; self.raw.write_bytes(b"NOT A PROVISIONING PROFILE\0synthetic marker\xff")
        self.old=b"previous staged resource (not a profile)"
        self.dest.write_bytes(self.old)
    def mkapp(self,path,identifier):
        path.mkdir(parents=True); (path/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":identifier,"CFBundleExecutable":"Inert","CFBundleVersion":"1"})); (path/"Inert").write_bytes(bytes(4096))
    def observe(self,mode,grants=None,overrides=None):
        profile={"Entitlements":copy.deepcopy(DEFAULT if grants is None else grants),"ApplicationIdentifierPrefix":[PREFIX],"Platform":["iOS"],"TeamIdentifier":[TEAM]}
        if overrides:profile.update(overrides)
        p=self.w/"shape.plist";p.write_bytes(plistlib.dumps(profile))
        result=subprocess.run([probe,mode,self.app,self.raw,p],check=True,capture_output=True,timeout=15)
        return result.stdout
    def test_original_compared_with_reviewed_entry(self):
        self.assertIn(b"ENTRY REJECTED",self.observe("legacy"))
        self.assertFalse(self.dest.exists(),"original native root unlinks the profile before signing")
        self.dest.write_bytes(self.old)
        self.assertIn(b"ENTRY REJECTED reason 4",self.observe("entry"))
        self.assertEqual(self.dest.read_bytes(),self.raw.read_bytes(),"new root was staged BEFORE executable signing")
        # Both attempts must reject non-executable inert input.
    def test_exact_minimal_replaces_by_inode_and_seals_original_bytes(self):
        keep=self.w/"readonly-source";os.link(self.dest,keep);keep.chmod(0o444)
        output=self.observe("prepare")
        split=b"SEALED\n";self.assertIn(split,output);manifest=plistlib.loads(output.split(split,1)[1])
        self.assertEqual(keep.read_bytes(),self.old)
        self.assertNotEqual(self.dest.stat().st_ino,keep.stat().st_ino)
        raw=self.raw.read_bytes();self.assertEqual(self.dest.read_bytes(),raw)
        self.assertEqual(manifest["files"]["embedded.mobileprovision"],hashlib.sha1(raw).digest())
        self.assertEqual(manifest["files2"]["embedded.mobileprovision"]["hash2"],hashlib.sha256(raw).digest())
    def test_unknown_or_wildcard_rights_declined_not_rewritten(self):
        for changes in ({"application-identifier":PREFIX+".*"},{"application-identifier":PREFIX+".org.fixture.other"},
                        {"get-task-allow":True},{"aps-environment":"development"},
                        {"com.apple.security.application-groups":["group.authorized.by.profile.only"]},
                        {"keychain-access-groups":[PREFIX+".*"]},{"keychain-access-groups":[IDENTITY,IDENTITY]},
                        {"com.apple.developer.team-identifier":"NOTTHEOWNER"}):
            with self.subTest(changes=changes):
                self.assertIn(b"REJECTED reason 5",self.observe("prepare",{**DEFAULT,**changes}))
                self.assertEqual(self.dest.read_bytes(),self.old)
    def test_wrong_prefix_platform_or_team_declined_before_write(self):
        for changes in ({"ApplicationIdentifierPrefix":["bad"]},{"Platform":["tvOS"]},{"TeamIdentifier":[TEAM,TEAM]}):
            self.assertIn(b"REJECTED reason 5",self.observe("prepare",overrides=changes));self.assertEqual(self.dest.read_bytes(),self.old)
    def test_distinct_nested_required_target_never_receives_host_profile(self):
        ext=self.app/"PlugIns"/"Widget.appex";self.mkapp(ext,TARGET+".widget")
        extp=ext/"embedded.mobileprovision";extp.write_bytes(b"existing extension marker")
        self.assertIn(b"ENTRY REJECTED reason 5 member PlugIns/Widget.appex/embedded.mobileprovision",self.observe("entry"))
        self.assertEqual(self.dest.read_bytes(),self.old);self.assertEqual(extp.read_bytes(),b"existing extension marker")
    def test_existing_fixed_temp_name_preserved(self):
        tmp=self.app/".feather-profile-in-progress";tmp.write_bytes(b"existing user resource")
        self.assertIn(b"REJECTED reason 6",self.observe("prepare"));self.assertEqual(tmp.read_bytes(),b"existing user resource")
        self.assertEqual(self.dest.read_bytes(),self.old)
    def test_cancel_changes_nothing(self):
        self.assertIn(b"REJECTED",self.observe("cancel"));self.assertEqual(self.dest.read_bytes(),self.old)
    def test_changed_bytes_rejected_not_repaired_after_hashing(self):
        self.assertIn(b"SEAL REJECTED",self.observe("changed"));self.assertEqual(self.dest.read_bytes(),b"changed fixture bytes")
if __name__=="__main__":unittest.main()
