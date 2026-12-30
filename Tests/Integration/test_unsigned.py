"""IPA-level fail-closed checks. The optional Linux tooling signs our own harmless program, not a mock signature."""
import io, os, pathlib, plistlib, shutil, struct, subprocess, sys, tempfile, unittest, zipfile
from macho import inspect
from verify_ipa import HOST,WIDGET,verify


def thin(signature=False,cpu=0x100000c,kind=2):
    cmd=struct.pack('<IIII',0x1d,16,48,1) if signature else b''
    return struct.pack('<IIIIIIII',0xfeedfacf,cpu,0,kind,int(signature),len(cmd),0,0)+cmd+(b'x' if signature else b'')

def fixture(host,widget,extras=()):
    buf=io.BytesIO()
    with zipfile.ZipFile(buf,'w') as z:
        for folder,exe,pkg,floor,ident in [(HOST,host,'APPL','16.0','org.test'),(WIDGET,widget,'XPC!','16.1','org.test.activity')]:
            data=dict(CFBundleExecutable='Test',CFBundleVersion='9',CFBundleShortVersionString='1.2',
                      CFBundleIdentifier=ident,CFBundlePackageType=pkg,MinimumOSVersion=floor,CFBundleSupportedPlatforms=['iPhoneOS'])
            if folder==HOST:data['NSSupportsLiveActivities']=True
            else:data['NSExtension']={'NSExtensionPointIdentifier':'com.apple.widgetkit-extension'}
            z.writestr(folder+'/Info.plist',plistlib.dumps(data))
            i=zipfile.ZipInfo(folder+'/Test');i.external_attr=0o100755<<16;z.writestr(i,exe)
        for k,v in extras:z.writestr(k,v)
    buf.seek(0);return buf

class Unsigned(unittest.TestCase):
    def test_no_signature_in_host_widget_or_arbitrary_nested_image(self):
        u,s=thin(),thin(True)
        self.assertEqual(verify(fixture(u,u),unsigned=True)['signing'],'unsigned')
        for h,w,extra in [(s,u,[]),(u,s,[]),(u,u,[(HOST+'/Frameworks/F.framework/F',s)]),
                            (u,u,[(HOST+'/named-like-a-resource.bin',s)])]:
            with self.subTest(extra=bool(extra)),self.assertRaisesRegex(ValueError,'LC_CODE_SIGNATURE'):
                verify(fixture(h,w,extra),unsigned=True)
    def test_reject_seal_profile_wrong_arch_wrong_filetype_or_malformed(self):
        u=thin()
        for path in (WIDGET+'/_CodeSignature/CodeResources',HOST+'/CodeResources',HOST+'/framework/OTHER.MOBILEPROVISION'):
            with self.subTest(path=path),self.assertRaises(ValueError):verify(fixture(u,u,[(path,b'x')]),unsigned=True)
        for exe in (b'not an executable',thin(cpu=7),thin(kind=1),u[:20],thin(True)[:-1]):
            with self.subTest(size=len(exe)),self.assertRaises(ValueError):verify(fixture(u,exe),unsigned=True)
    def test_fat_slice_with_signature_is_rejected(self):
        a=thin();b=thin(True,cpu=0x1000007)
        fat=struct.pack('>II',0xcafebabe,2)+struct.pack('>IIIII',0x100000c,0,48,len(a),0)+struct.pack('>IIIII',0x1000007,0,48+len(a),len(b),0)+a+b
        with self.assertRaisesRegex(ValueError,'LC_CODE_SIGNATURE'):verify(fixture(a,fat),unsigned=True)
    @unittest.skipUnless(sys.platform=='linux','Darwin tests instead use real Apple codesign and own fixtures')
    def test_real_llvm_linker_adhoc_and_unsigned_ipa(self):
        clang=shutil.which('clang')
        # Swift Linux's bundled lld may be built without iOS as a supported platform; distro LLVM is preferred.
        candidates=[os.getenv('FEATHER_TEST_LD64')]+[str(p) for p in sorted(pathlib.Path('/usr/lib').glob('llvm-*/bin/ld64.lld'),reverse=True)]+[shutil.which('ld64.lld')]
        if not clang or not any(candidates):
            if os.getenv('GITHUB_ACTIONS')=='true':self.fail('LLVM clang + Mach-O linker required in hosted CI')
            self.skipTest('requires clang and ld64.lld (or FEATHER_TEST_LD64)')
        with tempfile.TemporaryDirectory() as t:
            t=pathlib.Path(t);src=t/'test.c';obj=t/'test.o';src.write_text('int main(void){return 0;}\n')
            subprocess.run([clang,'-target','arm64-apple-ios16.0','-ffreestanding','-c',src,'-o',obj],check=True)
            for ld in dict.fromkeys(c for c in candidates if c):
                common=[ld,'-arch','arm64','-platform_version','ios','16.0','26.2','-e','_main',str(obj)]
                if subprocess.run(common+['-adhoc_codesign','-o',str(t/'s')],capture_output=True).returncode==0:break
            else:self.fail('available ld64.lld cannot produce an iOS ad-hoc Mach-O')
            subprocess.run(common+['-no_adhoc_codesign','-o',str(t/'u')],check=True)
            u,s=(t/'u').read_bytes(),(t/'s').read_bytes()
            with (t/'s').open('rb') as f: signed=inspect(f,len(s),sections=True)[0]
            with (t/'u').open('rb') as f: clear=inspect(f,len(u),sections=True)[0]
            self.assertTrue(signed['has_lc_code_signature']);self.assertFalse(clear['has_lc_code_signature'])
            self.assertGreater(clear['section_count'],0);self.assertEqual(signed['section_sha256'],clear['section_sha256'])
            self.assertIn(b'\xfa\xde\x0c\xc0',s)  # actual linker-produced superblob, no certificates
            verify(fixture(u,u),unsigned=True)
            with self.assertRaisesRegex(ValueError,'LC_CODE_SIGNATURE'):verify(fixture(u,s),unsigned=True)

if __name__=='__main__':unittest.main()
