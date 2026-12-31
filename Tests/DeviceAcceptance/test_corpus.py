import hashlib,json,pathlib,sys,tempfile,unittest,zipfile
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parent))
from unittest.mock import patch
import make_corpus as c
class Corpus(unittest.TestCase):
 def test_smoke(self):
  with tempfile.TemporaryDirectory() as td:
   p=pathlib.Path(td)/'smoke.zip'
   r=c.generate(p,'smoke','mixed',True,False)
   self.assertEqual(r['logicalResourceBytes'],8<<20)
   with zipfile.ZipFile(p) as z:
    self.assertIsNone(z.testzip());m=json.loads(z.read(c.ROOT+'FixtureManifest.json'));self.assertTrue(m['hostOnly'])
    for f in m['resources']:
     b=z.read(c.ROOT+'FixtureAssets/'+f['name']);self.assertEqual((len(b),hashlib.sha256(b).hexdigest()),(f['bytes'],f['sha256']))
   with self.assertRaises(SystemExit):c.generate(p,'smoke','opaque',True,False)
 def test_apple_lipo_receives_input_before_architectures(self):
  # Test the argv contract independently of SDK availability. The CI Mac still
  # really compiles the original fixture and runs Apple's lipo.
  calls=[]
  def command(argv,**opts):
   calls.append(argv)
   if argv[:3]==['xcrun','--sdk','iphoneos'] and 'clang' in argv:
    pathlib.Path(argv[argv.index('-o')+1]).write_bytes(b'fixture-only synthetic compiler output')
   elif argv[:2]==['xcrun','lipo']:
    self.assertTrue(pathlib.Path(argv[2]).is_file());self.assertEqual(argv[3:],['-verify_arch','arm64'])
   else:self.fail('unexpected tool')
  with tempfile.TemporaryDirectory() as td,patch.object(c.platform,'system',return_value='Darwin'),patch.object(c.subprocess,'check_output',return_value='/test-sdk'),patch.object(c.subprocess,'run',side_effect=command):
   c.generate(pathlib.Path(td)/'test.ipa','smoke','mixed',False,False)
  self.assertEqual(len(calls),2)
 def test_large_default_refused(self):
  with tempfile.TemporaryDirectory() as td:
   p=pathlib.Path(td)/'large.zip'
   with self.assertRaises(SystemExit):c.generate(p,'dense20','opaque',True,False)
   self.assertFalse(p.exists())
if __name__=='__main__':unittest.main()
