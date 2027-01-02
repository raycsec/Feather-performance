"""Test the host evidence rules on actual local bytes; never native UI evidence."""
from pathlib import Path
import json, tempfile, unittest
from unittest.mock import patch
from test_targeted_provider import run

class PublisherEvidence(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup)
        root=Path(self.tmp.name);self.root=root
        self.d=root/'Documents/Downloads';self.d.mkdir(parents=True)
        self.folder=root/'Documents/Feather QA Source';self.folder.mkdir()
        self.good=self.d/run.source_case()[1];run.gate.seed.fixture(self.good,['CI Local Fixture'])
        for p,b in ((self.d/'Feather-QA-Broken.ipa',run.BAD_BYTES),(self.folder/'Origin.txt',run.MARKER)):
            p.write_bytes(b);p.chmod(0o444)

    def test_source_change_is_rejected_never_repaired(self):
        for p in (self.good,self.d/'Feather-QA-Broken.ipa',self.folder/'Origin.txt'):
            with self.subTest(p=p.name):
                initial=p.read_bytes()
                p.chmod(0o644)
                with self.assertRaises(run.gate.native.Stop):run.attest_published(self.root)
                altered=initial[:-1]+bytes([initial[-1]^1])
                p.write_bytes(altered);p.chmod(0o444)
                with self.assertRaises(run.gate.native.Stop):run.attest_published(self.root)
                self.assertEqual(p.read_bytes(),altered)
                p.chmod(0o644);p.write_bytes(initial);p.chmod(0o444)
        self.assertEqual(run.attest_published(self.root),(run.source_case(),run.BAD_BYTES))

    def test_missing_source_not_created_and_symlink_denied(self):
        self.good.rename(self.good.with_suffix('.elsewhere'))
        with self.assertRaises((FileNotFoundError,run.gate.native.Stop)):run.attest_published(self.root)
        self.assertFalse(self.good.exists())
        self.good.symlink_to(self.good.with_suffix('.elsewhere'))
        with self.assertRaises(run.gate.native.Stop):run.attest_published(self.root)
        self.assertTrue(self.good.is_symlink())

    def test_route_note_is_bounded_and_names_are_never_exposed(self):
        p=self.root/'Documents/local-picker-product-route.txt'
        with patch.object(run,'container',return_value=self.root):
            self.assertEqual(run.route_receipt('device','product'),[])
            p.write_text('shelf:10000\nshelfDidNotOpen:10000\n')
            rows=run.route_receipt('device','product')
            self.assertTrue(rows[0]['visible']['shelf'])
            self.assertFalse(rows[1]['visible']['uniqueRoot'])
            for raw in ('user-private-filename:11111','entry:111110','x'*2050,'entry:00000\n'*49):
                p.write_text(raw);self.assertEqual(run.route_receipt('device','product'),[])
            with self.assertRaises(run.Failure):run.route_receipt('anything','../product')

    def test_control_failure_cannot_be_used_as_acceptance(self):
        with patch.object(run,'tool',side_effect=run.Failure('standalone-provider-failed')),patch.object(run,'route_receipt',return_value=[]):
            obs=run.observe_after_failure('dev','spec',self.root,{})
        self.assertEqual(obs,{'status':'not-demonstrated','productPass':False,'importAttempted':False,'route':[]})
    def test_even_successful_control_is_explicitly_not_product_proof(self):
        row=[dict(nodeType='Test Case',nodeIdentifier='FeatherSmoke/'+run.CONTROL+'()',result='Passed')]
        with patch.object(run,'tool',side_effect=['', '{}',json.dumps(dict(testNodes=row))]),patch.object(run.exact,'attest_summary',return_value={'architecture':'arm64'}),patch.object(run,'route_receipt',return_value=[]):
            obs=run.observe_after_failure('dev','spec',self.root,{})
        self.assertEqual(obs['status'],'standalone-files-visible')
        self.assertFalse(obs['productPass']);self.assertFalse(obs['importAttempted'])
        row[0]['nodeIdentifier']='FeatherSmoke/notTheControl()'
        with patch.object(run,'tool',side_effect=['','{}',json.dumps(dict(testNodes=row))]),patch.object(run.exact,'attest_summary',return_value={}),patch.object(run,'route_receipt',return_value=[]):
            self.assertEqual(run.observe_after_failure('dev','spec',self.root,{})['status'],'not-demonstrated')

if __name__=='__main__':unittest.main()
