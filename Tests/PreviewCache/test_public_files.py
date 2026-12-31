"""Native opt-in provenance + live directory/ownership checks, offline and synthetic."""
import ctypes as C
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SRC=Path(__file__).resolve().parents[2]/'Feather/Backend/Storage/PreviewCache'
class Policy(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp=tempfile.TemporaryDirectory();cls.addClassCleanup(tmp.cleanup);p=Path(tmp.name)/'test.so'
        apple=sys.platform=='darwin'
        subprocess.run(['cc','-Wall','-Wextra','-Werror','-O2','-fPIC','-dynamiclib' if apple else '-shared',
                        SRC/'FeatherPreviewFiles.c',*(() if apple else ('-lcrypto',)),'-o',p],check=True)
        cls.lib=C.CDLL(str(p))
        cls.lib.fpc_public_icon_pair.argtypes=[C.c_char_p,C.c_char_p]
        cls.lib.fpc_directory.argtypes=[C.c_char_p,C.c_char_p,C.c_int]
        cls.lib.fpc_same_directory.argtypes=[C.c_int,C.c_int]
        cls.lib.fpc_reclaim_measured.argtypes=[C.c_int,C.c_int,C.c_int,C.c_char_p,C.c_char_p,C.c_char_p,C.POINTER(C.c_uint64)]
    def test_explicit_provenance_candidates_only(self):
        root=b'https://raw.githubusercontent.com/members/library/main/'
        selected=root+b'selected.json';img=root+b'images/ordinary.png'
        pair=self.lib.fpc_public_icon_pair
        self.assertEqual(pair(selected,img),1)
        for altered in [img+b'?token=x',img+b'#secret',img.replace(b'members/',b'other/'),img.replace(b'library/',b'library2/'),
                        img.replace(b'com/',b'com.evil.invalid/'),img.replace(b'com/',b'com:444/'),img.replace(b'//raw',b'//me@raw'),
                        img.replace(b'https:',b'http:'),img.replace(b'main/',b'main/../'),img.replace(b'main/',b'main/%2F/'),
                        img.replace(b'main/',b'main/.private/'),img.replace(b'png',b'svg'),img.replace(b'main/',b'/'),b'file:///my/image.png',
                        None, b'A'*1100]:
            self.assertEqual(pair(selected,altered),0,altered)
        for src in [None,selected+b'?private=true',img,selected.replace(b'raw.',b'')]:
            self.assertEqual(pair(src,img),0)
    def test_real_dir_swap_unknown_and_symlink_preservation(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);name=b'src-00000000-0000-4000-8000-000000000001.png'
            def directory(relative,create=1):
                return self.lib.fpc_directory(bytes(root),relative.encode(),create)
            first=directory('Files/Public Source Icons');q=directory('Private/Quarantine');r=directory('Files/Recovered Items')
            pool=root/'Files/Public Source Icons';park=pool.with_name('Moved')
            pool.rename(park);pool.mkdir()
            live=directory('Files/Public Source Icons',0)
            self.assertFalse(self.lib.fpc_same_directory(first,live))
            self.assertTrue(self.lib.fpc_same_directory(live,live))
            payload=b'generated-pixels';digest=hashlib.sha256(payload).hexdigest().encode();used=C.c_uint64()
            path=pool/os.fsdecode(name);foreign=b'unknown user file'
            def reclaim():
                return self.lib.fpc_reclaim_measured(live,q,r,name,digest,b'preserved',C.byref(used))
            path.write_bytes(foreign);self.assertEqual(reclaim(),0);self.assertEqual(path.read_bytes(),foreign)
            path.unlink();path.symlink_to(root/'Private');self.assertEqual(reclaim(),0);self.assertTrue(path.is_symlink())
            path.unlink();path.write_bytes(payload);self.assertEqual(reclaim(),0);self.assertFalse(path.exists())
            pool.rmdir();pool.symlink_to(root/'Private',target_is_directory=True)
            self.assertLess(directory('Files/Public Source Icons',0),0)
            for fd in (first,live,q,r):os.close(fd)
if __name__=='__main__':unittest.main(verbosity=2)
