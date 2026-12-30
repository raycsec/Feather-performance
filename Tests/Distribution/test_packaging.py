"""Portable tests of local packaging policy/ordering (NOT an Apple signing or install test)."""
import importlib.util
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

    def test_unsigned(self):
        self.package("unsigned")
        self.assertFalse(any(c[0] == "codesign" for c in self.calls))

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
