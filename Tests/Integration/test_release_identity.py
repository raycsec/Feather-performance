import copy
import io
import plistlib
import unittest
import zipfile
from pathlib import Path

from release_identity import HOST, WIDGET, RELEASE_ID, check_archive, check_plists, configured_release_version

ROOT = Path(__file__).resolve().parents[2]


class ReleaseIdentity(unittest.TestCase):
    def setUp(self):
        config = (ROOT / "Feather.xcconfig").read_text().splitlines()
        self.assertIn("FEATHER_PRODUCT_BUNDLE_IDENTIFIER=" + RELEASE_ID, config)
        # Exercise the source plist structure portably; CI independently inspects Xcode's built binary plists.
        self.host = plistlib.loads((ROOT / "Feather/Resources/Info.plist").read_bytes()
                                  .replace(b"$(PRODUCT_BUNDLE_IDENTIFIER)", RELEASE_ID.encode()))
        self.host["CFBundleIdentifier"] = RELEASE_ID
        self.ext = {"CFBundleIdentifier": RELEASE_ID + ".activity"}
        version = configured_release_version()
        for target in (self.host,self.ext):
            target.update(CFBundleShortVersionString=version, CFBundleVersion=version)


    def test_old_consistent_marketing_and_build_versions_are_rejected(self):
        old = "2.11.0"
        self.assertGreater(tuple(map(int,configured_release_version().split("."))), (2,11,0))
        for target in (self.host,self.ext):
            target.update(CFBundleShortVersionString=old,CFBundleVersion=old)
        with self.assertRaisesRegex(ValueError, "release CFBundleShortVersionString"):
            check_plists(self.host,self.ext)

    def test_every_packaged_target_version_field_must_match_the_configuration(self):
        for role in ("host","widget"):
            for key in ("CFBundleVersion","CFBundleShortVersionString"):
                with self.subTest(role=role,key=key):
                    host,widget=copy.deepcopy(self.host),copy.deepcopy(self.ext)
                    (host if role=="host" else widget)[key]="2.11.0"
                    with self.assertRaisesRegex(ValueError,"wrong "+role+" release "+key):
                        check_plists(host,widget)

    def test_binary_archive(self):
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, "w") as z:
            for name, obj in [(HOST, self.host), (WIDGET, self.ext)]:
                z.writestr(name + "/Info.plist", plistlib.dumps(obj, fmt=plistlib.FMT_BINARY))
        check_archive(stream)

    def test_old_consistent_pair_is_still_not_the_requested_product(self):
        self.host["CFBundleIdentifier"] = "old.feather"
        self.ext["CFBundleIdentifier"] = "old.feather.activity"
        with self.assertRaisesRegex(ValueError, "release host"):
            check_plists(self.host, self.ext)

    def test_mixed_extension_and_background_identity(self):
        with self.assertRaisesRegex(ValueError, "Activity"):
            check_plists(self.host, {"CFBundleIdentifier": "old.feather.activity"})
        self.host["BGTaskSchedulerPermittedIdentifiers"] = ["old.feather.userTask.*"]
        with self.assertRaisesRegex(ValueError, "background"):
            check_plists(self.host, self.ext)

    def test_private_inbox_handler_must_use_host_namespace(self):
        for last in ("com.other.inbox.processing", RELEASE_ID + ".inbox.*", None):
            with self.subTest(last=last):
                broken = copy.deepcopy(self.host)
                broken["BGTaskSchedulerPermittedIdentifiers"] = [RELEASE_ID + ".userTask.*"] + ([last] if last else [])
                with self.assertRaisesRegex(ValueError, "background"):
                    check_plists(broken, self.ext)

    def test_stale_url_type_or_document_handler(self):
        for key in ("CFBundleURLTypes", "CFBundleDocumentTypes", "UTExportedTypeDeclarations"):
            with self.subTest(key=key):
                broken = copy.deepcopy(self.host)
                broken[key] = []
                with self.assertRaises(ValueError):
                    check_plists(broken, self.ext)


if __name__ == "__main__":
    unittest.main()
