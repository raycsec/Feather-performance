import io,plistlib,tempfile,unittest,zipfile
from verify_packaged import decode_table,scan_compiled,read_product_table,verify_license,ROOT,HOST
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


class RetiredSourcePrompts(unittest.TestCase):
 def archive(self,relative,contents):
    b=io.BytesIO()
    with zipfile.ZipFile(b,'w') as z:z.writestr(HOST+'/'+relative,contents)
    return zipfile.ZipFile(b)
 def test_product_counter_cannot_return_in_a_resource_or_binary(self):
    with self.archive("Feather",b"x"*(256*1024-5)+"Feather.shouldStar".encode("utf-8")) as z:
        with self.assertRaisesRegex(ValueError,"promotion marker"):scan_compiled(z,HOST)
 def test_even_one_localized_table_cannot_keep_a_dead_call_to_action(self):
    with self.archive("ja.lproj/Localizable.strings",plistlib.dumps({"Join Us on Discord":"旧文言"},fmt=plistlib.FMT_BINARY)) as z:
        with self.assertRaisesRegex(ValueError,"retired first-party label"):read_product_table(z,z.infolist()[0])
 def test_neutral_attribution_and_user_actions_remain_valid(self):
    with self.archive("en.lproj/Localizable.strings",plistlib.dumps({"Project attribution":"Project attribution","Original contributors":"Original contributors","Add Source":"Add Source","Share":"Share"})) as z:
        scan_compiled(z,HOST)
        self.assertEqual(len(read_product_table(z,z.infolist()[0])),4)
 def test_only_verbatim_offline_license_is_accepted(self):
    src=ROOT/'LICENSE'; canonical=src.read_bytes()
    with self.archive("LICENSE",canonical) as z:verify_license(z,src)
    for rel,contents in [("NotTheLicense",canonical),("LICENSE",canonical[:-30]),("LICENSE",b"?"+canonical[1:])]:
        with self.subTest(rel=rel,size=len(contents)),self.archive(rel,contents) as z:
            with self.assertRaisesRegex(ValueError,"packaged GPL license"):verify_license(z,src)
