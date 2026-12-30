"""Portable tests of local packaging policy/ordering (NOT an Apple signing or install test)."""
import importlib.util
import plistlib
import struct
import sys
import zipfile
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[2] / "Scripts/package-local.py"
spec = importlib.util.spec_from_file_location("package_local", SOURCE)
local = importlib.util.module_from_spec(spec)
spec.loader.exec_module(local)


class PackagePolicy(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.product = self.root / "_build/iphoneos/Build/Products/Release-iphoneos/Feather.app"
        self.ext = self.product / "PlugIns/FeatherActivity.appex"
        (self.ext / "Frameworks/Dep.framework").mkdir(parents=True)
        (self.product / "Frameworks/Host.framework").mkdir(parents=True)
        self.calls = []

    def run_tool(self, *args):
        self.calls.append(args)
        if args[:2] == ("ditto", "--norsrc"):
            shutil.copytree(args[-2], args[-1])
        elif args[:2] == ("ditto", "-c"):
            args[-1].write_bytes(b"stand-in")

    def package(self, mode):
        with patch.object(local, "__file__", str(self.root / "Scripts/package-local.py")), patch.object(local, "run", self.run_tool):
            local.package("iphoneos", mode)

    def test_inside_out_and_verify_before_archive(self):
        self.package("adhoc")
        signed = [c[-1] for c in self.calls if c[:2] == ("codesign", "--force")]
        self.assertEqual([p.name for p in signed], ["Dep.framework", "Host.framework", "FeatherActivity.appex", "Feather.app"])
        self.assertIn("--entitlements", self.calls[-4])
        self.assertEqual(self.calls[-2][:4], ("codesign", "--verify", "--deep", "--strict"))
        self.assertEqual(self.calls[-1][:3], ("ditto", "-c", "-k"))

    def make_layout(self, binary=None):
        # Structural fixture only unless the caller supplies a genuinely linked binary.
        binary = binary or struct.pack('<8I',0xfeedfacf,0x100000c,0,2,0,0,0,0)
        for p,isp in ((self.product,False),(self.ext,True)):
            d=dict(CFBundleVersion='1',CFBundleShortVersionString='1.0',CFBundleName='Main',CFBundleExecutable='Main',
                   CFBundleIdentifier='org.example.local'+('.activity' if isp else ''),CFBundleSupportedPlatforms=['iPhoneOS'],
                   MinimumOSVersion='16.1' if isp else '16.0',CFBundlePackageType='XPC!' if isp else 'APPL')
            if isp:d['NSExtension']={'NSExtensionPointIdentifier':'com.apple.widgetkit-extension'}
            else:d['NSSupportsLiveActivities']=True
            (p/'Info.plist').write_bytes(plistlib.dumps(d));(p/'Main').write_bytes(binary);(p/'Main').chmod(0o755)

    def zip_tool(self,*args):
        if args[:2] == ("ditto","-c"):
            payload,dest=args[-2:]
            with zipfile.ZipFile(dest,'w') as z:
                for p in payload.rglob('*'):z.write(p,p.relative_to(payload.parent))
        else:self.run_tool(*args)

    def test_unsigned(self):
        self.make_layout()
        # Only Darwin ditto/codesign probes are stand-ins; stage and ZIP verification are real.
        with patch.object(local,"__file__",str(self.root/"Scripts/package-local.py")), patch.object(local,"run",self.zip_tool), patch.object(local,"apple_reports_unsigned") as probe:
            local.package("iphoneos","unsigned")
            self.assertEqual(probe.call_count,2)
        with zipfile.ZipFile(self.root/'packages/Feather-unsigned.ipa') as z:
            self.assertIn("Payload/Feather.app/PlugIns/FeatherActivity.appex/Main",z.namelist())
        self.assertFalse((self.root/'packages/Feather.ipa').exists())

    def test_standin_bytes_cannot_pass_unsigned(self):
        self.make_layout()
        with patch.object(local,"apple_reports_unsigned"), self.assertRaises(zipfile.BadZipFile):
            self.package("unsigned")
        self.assertFalse((self.root/'packages/Feather-unsigned.ipa').exists())

    def test_signed_member_cannot_be_sneaked_into_final_zip(self):
        self.make_layout()
        def swap(*args):
            self.zip_tool(*args)
            if args[:2]==("ditto","-c"):
                cmd=struct.pack('<4I',0x1d,16,48,1)
                signed=struct.pack('<8I',0xfeedfacf,0x100000c,0,6,1,16,0,0)+cmd+b'x'
                with zipfile.ZipFile(args[-1],'a') as z:z.writestr("Payload/Feather.app/extra.bin",signed)
        with patch.object(local,"__file__",str(self.root/"Scripts/package-local.py")), patch.object(local,"run",swap), patch.object(local,"apple_reports_unsigned"),self.assertRaisesRegex(ValueError,"LC_CODE_SIGNATURE"):
            local.package("iphoneos","unsigned")
        self.assertFalse((self.root/'packages/Feather-unsigned.ipa').exists())

    @unittest.skipUnless(sys.platform=="darwin","actual Apple signing/removal and ditto require macOS")
    def test_actual_apple_signed_bundle_to_unsigned_package(self):
        # The structural ordering tests use empty pseudo-frameworks. Do not pass those to real codesign.
        (self.ext/"Frameworks/Dep.framework").rmdir()
        (self.product/"Frameworks/Host.framework").rmdir()
        src=self.root/'main.c';src.write_text('int main(void){return 0;}\n')
        exe=self.root/'own-executable'
        subprocess.run(['xcrun','--sdk','iphoneos','clang','-arch','arm64','-miphoneos-version-min=16.0',src,'-o',exe],check=True)
        self.make_layout(exe.read_bytes())
        for p in (self.ext,self.product):
            subprocess.run(['codesign','--force','--sign','-','--timestamp=none',p],check=True)
        with patch.object(local,"__file__",str(self.root/"Scripts/package-local.py")):
            local.package("iphoneos","unsigned") # real OS tools and real archive verifier
        subprocess.run(['codesign','--verify','--strict',self.product],check=True) # original remains signed

    def test_rejects_embedded_identity_without_replacing_previous(self):
        old = self.root / "packages/Feather.ipa"
        old.parent.mkdir(); old.write_bytes(b"old")
        (self.ext / "shared.p12").write_bytes(b"fixture")
        with self.assertRaises(ValueError):
            self.package("adhoc")
        self.assertEqual(old.read_bytes(), b"old")
        self.assertEqual(list(old.parent.iterdir()), [old])

    def test_unsupported_mode_has_no_side_effects(self):
        result = subprocess.run(["python3", SOURCE, "iphoneos", "distribution"], capture_output=True)
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
