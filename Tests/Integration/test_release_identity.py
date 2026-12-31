import copy
import io
import plistlib
import unittest
import zipfile
from pathlib import Path

from release_identity import HOST, WIDGET, RELEASE_ID, check_archive, check_plists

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
