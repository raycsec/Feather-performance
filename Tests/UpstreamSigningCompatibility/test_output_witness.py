"""Small structural/read-only regression. Fake observer tests only the reporting contract, never Apple trust."""
import os,pathlib,plistlib,shutil,struct,tempfile,unittest
from unittest.mock import patch
import compare_authorized_outputs as witness

class Witness(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        self.root=pathlib.Path(self.tmp.name)/'Sample.app';self.root.mkdir()
        self.info={'CFBundleIdentifier':'org.example.local','CFBundleExecutable':'Mine'}
        (self.root/'Info.plist').write_bytes(plistlib.dumps(self.info))
        exe=struct.pack('<8I',0xfeedfacf,0x0100000c,0,2,1,72,0,0)+struct.pack('<II16sQQQQIIII',0x19,72,b'__TEXT',0x100000000,4096,0,104,5,5,0,0)
        (self.root/'Mine').write_bytes(exe);(self.root/'Readme').write_bytes(b'original')
    def test_resource_contents_and_tree_digest(self):
        a,stamps=witness.material(self.root);(self.root/'Readme').write_bytes(b'changed!')
        b,_=witness.material(self.root)
        self.assertNotEqual(a['resources'],b['resources']);self.assertNotEqual(a['treeDigest'],b['treeDigest'])
        with self.assertRaises(witness.Unsupported):witness.verify_unchanged(self.root,stamps)
    def test_binary_vs_xml_changes_archive_but_not_claimed_plist_content(self):
        a,_=witness.material(self.root);(self.root/'Info.plist').write_bytes(plistlib.dumps(self.info,fmt=plistlib.FMT_BINARY))
        b,_=witness.material(self.root);self.assertEqual(a['resources'],b['resources']);self.assertNotEqual(a['treeDigest'],b['treeDigest'])
    def test_refuses_absent_executable(self):
        (self.root/'Mine').unlink()
        with self.assertRaises(witness.Unsupported):witness.material(self.root)
    def test_refuses_links(self):
        (self.root/'alias').symlink_to('Mine')
        with self.assertRaises(witness.Unsupported):witness.material(self.root)
    def test_missing_target_or_changed_observed_leaf_cannot_report_match(self):
        old=self.root.with_name('Old.app');new=self.root.with_name('New.app')
        shutil.copytree(self.root,old);shutil.copytree(self.root,new)
        with patch.object(witness,'signed',side_effect=[({'test':'a'},{'test':'b'}),({'test':'a'},{'test':'c'})]):
            r=witness.report(self.root,old,new)
        self.assertFalse(r['comparisonsMatched']);self.assertFalse(r['revocationAndAppleAuthorizationConfirmed'])
        self.assertFalse(r['physicalInstallOrLaunchObserved'])
        w=new/'PlugIns/Widget.appex';w.parent.mkdir();shutil.copytree(self.root,w)
        with patch.object(witness,'signed',return_value=({},{})):
            b=witness.report(self.root,old,new)
        self.assertFalse(b['observations']['sameTargetsAndExecutableNames'])
    def test_matching_double_does_not_attest_install_or_authority(self):
        old=self.root.with_name('Old.app');new=self.root.with_name('New.app')
        shutil.copytree(self.root,old);shutil.copytree(self.root,new)
        with patch.object(witness,'signed',return_value=({'dummy':'1'},{'dummy':'2'})):
            r=witness.report(self.root,old,new)
        self.assertTrue(r['comparisonsMatched']);self.assertFalse(r['sourceArtifactAndBuildProvenanceAttested'])
        self.assertFalse(r['revocationAndAppleAuthorizationConfirmed']);self.assertFalse(r['physicalInstallOrLaunchObserved'])
if __name__=='__main__': unittest.main()
