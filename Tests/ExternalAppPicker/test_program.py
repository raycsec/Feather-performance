"""Only artificial headers; never load a program, sign, install, or read an existing app."""
import ctypes as c, os, struct, subprocess, tempfile, unittest
from pathlib import Path
root=Path(__file__).resolve().parents[2]/'Feather/Utilities'
class Programs(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp=tempfile.TemporaryDirectory(); cls.addClassCleanup(cls.tmp.cleanup)
        so=Path(cls.tmp.name)/'test.so'
        subprocess.run(['cc','-Werror','-Wall','-Wextra','-O2','-shared','-fPIC',str(root/'ExternalApp/ExternalAppProgram.c'),
                        str(root/'SignaturePresence/FPSignaturePresence.c'),'-o',str(so)],check=True)
        cls.lib=c.CDLL(str(so)); cls.lib.fe_external_program.argtypes=[c.c_int,c.c_uint64,c.c_uint32]
        cls.lib.fe_external_program_status.argtypes=cls.lib.fe_external_program.argtypes
        cls.lib.fe_external_signature_hint.argtypes=[c.c_int,c.c_uint64]
    def check(self, header, expected, kind=2, status=None):
        with tempfile.TemporaryFile() as f:
            f.write(header);f.flush()
            self.assertEqual(self.lib.fe_external_program(f.fileno(),len(header),kind),expected)
            self.assertEqual(self.lib.fe_external_program_status(f.fileno(),len(header),kind),expected if status is None else status)
            self.assertEqual(self.lib.fe_external_signature_hint(f.fileno(),len(header)),0)
            self.assertEqual(os.pread(f.fileno(),len(header),0),header)
    def header(self,kind=2,n=1,span=24,cpu=0x0100000c):
        return struct.pack('<8I',0xfeedfacf,cpu,0,kind,n,span,0,0)
    def test_supported_header_shapes_only(self):
        for k in (2,6,8):
            self.check(self.header(kind=k)+struct.pack('<6I',0x2c,24,56,0,0,0),1,k)
    def test_protected_marker_is_refused_without_decoding(self):
        self.check(self.header()+struct.pack('<6I',0x2c,24,56,0,1,0),0,status=2)
    def test_read_failure_is_not_a_protection_or_format_claim(self):
        self.assertEqual(self.lib.fe_external_program_status(-1,64,2),3)
        self.assertEqual(self.lib.fe_external_program(-1,64,2),0)
    def test_reject_invalid(self):
        cmd=struct.pack('<6I',0x2c,24,56,0,0,0)
        for h in (b'',self.header()[:-8],self.header(kind=6)+cmd,self.header(n=2)+cmd,self.header(cpu=1)+cmd,
                  self.header(span=16)+cmd,self.header()+cmd[:8],self.header()+struct.pack('<6I',0x2c,0,0,0,0,0)):
            self.check(h,0)
if __name__=='__main__':unittest.main()
