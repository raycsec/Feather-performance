"""Format/dispatch tests, not identity or trust tests. No private keys."""
import ctypes, pathlib, platform, struct, subprocess, tempfile, unittest
ROOT=pathlib.Path(__file__).resolve().parents[2]
def be(*v): return struct.pack('>'+'I'*len(v),*v)
def example(cms=True):
    cd=be(0xfade0c02,44)+bytes(36)
    sig=be(0xfade0b01,9)+b'x' if cms else be(0xfade0b01,8)
    data=be(0xfade0cc0,28+len(cd)+len(sig),2,0,28,0x10000,28+len(cd))+cd+sig
    header=struct.pack('<8I',0xfeedfacf,0x100000c,0,2,1,16,0,0)
    return header+struct.pack('<4I',0x1d,16,48,len(data))+data
class Presence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir=tempfile.TemporaryDirectory(); cls.base=pathlib.Path(cls.dir.name)
        lib=cls.base/'inspect.so'
        subprocess.run(['cc','-std=gnu11','-D_POSIX_C_SOURCE=200809L','-Wall','-Werror','-fPIC',('-dynamiclib' if platform.system()=='Darwin' else '-shared'),str(ROOT/'Feather/Utilities/SignaturePresence/FPSignaturePresence.c'),'-o',str(lib)],check=True)
        cls.call=ctypes.CDLL(str(lib)).fp_embedded_signature_present; cls.call.argtypes=[ctypes.c_char_p]
    def check(self,b):
        p=self.base/'check';p.write_bytes(b);return self.call(bytes(p))
    def test_detects_structure_not_trust(self):self.assertEqual(self.check(example()),1)
    def test_unsigned(self):self.assertEqual(self.check(b'not a signed executable'),0)
    def test_ad_hoc(self):self.assertEqual(self.check(example(False)),0)
    def test_short(self):self.assertEqual(self.check(example()[:-3]),0)
    def test_universal(self):
        s=example();self.assertEqual(self.check(be(0xcafebabe,1,0x100000c,0,28,len(s),0)+s),1)
    def test_missing_second_slice(self):
        s=example();self.assertEqual(self.check(be(0xcafebabe,2,0x100000c,0,48,len(s),0,7,0,48+len(s),48,0)+s),0)
    def test_symlink_not_followed(self):
        p=self.base/'source';p.write_bytes(example()); l=self.base/'link';l.symlink_to(p);self.assertEqual(self.call(bytes(l)),0)
if __name__=='__main__':unittest.main()
