import io,plistlib,tempfile,unittest,zipfile
from verify_packaged import decode_table,scan_compiled,HOST
class Packaged(unittest.TestCase):
 def test_binary(self):
    val={'test':'已导入'};self.assertEqual(decode_table(plistlib.dumps(val,fmt=plistlib.FMT_BINARY)),val)
 def test_absent(self):
    bio=io.BytesIO()
    with zipfile.ZipFile(bio,'w') as z:z.writestr(HOST+'/sample',b'ordinary Feed thumbnail')
    with zipfile.ZipFile(bio) as z:scan_compiled(z,HOST)
 def test_cross_chunk_utf16(self):
    bio=io.BytesIO()
    with zipfile.ZipFile(bio,'w') as z:z.writestr(HOST+'/Resources/table',b'x'*(256*1024-9)+'sponsors.claration.dev'.encode('utf-16-be'))
    with zipfile.ZipFile(bio) as z:
        with self.assertRaises(ValueError):scan_compiled(z,HOST)
 def test_retired_optional_payload_not_shipped(self):
    for item in ('unused.deb','SWCompression_SWCompression.bundle/Info.plist'):
        with self.subTest(item=item):
            bio=io.BytesIO()
            with zipfile.ZipFile(bio,'w') as z:z.writestr(HOST+'/'+item,b'ordinary inert fixture')
            with zipfile.ZipFile(bio) as z:
                with self.assertRaises(ValueError):scan_compiled(z,HOST)
