import hashlib,json,pathlib,sys,tempfile,unittest,zipfile
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parent))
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
 def test_large_default_refused(self):
  with tempfile.TemporaryDirectory() as td:
   p=pathlib.Path(td)/'large.zip'
   with self.assertRaises(SystemExit):c.generate(p,'dense20','opaque',True,False)
   self.assertFalse(p.exists())
if __name__=='__main__':unittest.main()
