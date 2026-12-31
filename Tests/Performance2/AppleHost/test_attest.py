import json,unittest
from pathlib import Path
import attest
class Test(unittest.TestCase):
 def setUp(self):
    self.raw=json.loads((Path(__file__).resolve().parents[1]/'linux-live-lease-roundtrip.json').read_text())
    self.sha=self.raw['arms']['candidate']['commit'];self.probe={'compiled_arm_crc_candidate':False,'selected_in_probe':'sdk-libz'};self.meta={'machine':'arm64','system':'Darwin'}
 def run_gate(self):return attest.attest(self.raw,self.sha,self.probe,self.meta)
 def test_fields(self):
    r=self.run_gate();self.assertIsNone(r['trials'][0]['metrics']['cold_import_read_chars']);self.assertIn('not iOS',r['scope'])
 def test_no_intel_or_bad_crc(self):
    self.meta['machine']='x86_64'
    with self.assertRaises(ValueError):self.run_gate()
    self.meta['machine']='arm64';self.probe['selected_in_probe']='armv8-ieee'
    with self.assertRaises(ValueError):self.run_gate()
 def test_no_skipped_trial_or_partial_verification(self):
    self.raw['trials'][0]['verified']['regular_members']-=1
    with self.assertRaises(ValueError):self.run_gate()
    self.raw['trials'].pop()
    with self.assertRaises(ValueError):self.run_gate()
if __name__=='__main__':unittest.main()
