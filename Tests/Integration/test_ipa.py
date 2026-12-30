#!/usr/bin/env python3
"""Small invented bundles (not apps, and not cryptographic signatures) exercise the layout checker."""
import io
import plistlib
import unittest
import zipfile

from verify_ipa import HOST, WIDGET, verify
from test_unsigned import Unsigned  # run true-unsigned boundary checks in this existing portable CI entry


class IPALayout(unittest.TestCase):
    def fixture(self, edit=None, omit=None, extras=()):
        stream = io.BytesIO()
        host = dict(CFBundlePackageType="APPL", MinimumOSVersion="16.0",
                    CFBundleIdentifier="test.ci", NSSupportsLiveActivities=True)
        widget = dict(CFBundlePackageType="XPC!", MinimumOSVersion="16.1", CFBundleIdentifier="test.ci.activity",
                      NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"})
        if edit:
            edit(host, widget)
        with zipfile.ZipFile(stream, "w") as archive:
            for folder, data in ((HOST, host), (WIDGET, widget)):
                data.update(CFBundleExecutable="Test", CFBundleSupportedPlatforms=["iPhoneOS"],
                            CFBundleShortVersionString="1.0", CFBundleVersion="1")
                archive.writestr(folder + "/Info.plist", plistlib.dumps(data))
                binary = zipfile.ZipInfo(folder + "/Test")
                binary.external_attr = 0o100755 << 16
                archive.writestr(binary, b"not executable; layout fixture")
                if omit != folder:
                    archive.writestr(folder + "/_CodeSignature/CodeResources", b"not a signature; layout fixture")
            for path in extras:
                archive.writestr(path, b"fake")
        stream.seek(0)
        return stream

    def test_layout(self):
        verify(self.fixture())

    def test_unsigned_missing_envelope(self):
        with self.assertRaises(KeyError):
            verify(self.fixture(omit=WIDGET))

    def test_extension_must_belong_to_host(self):
        with self.assertRaisesRegex(ValueError, "identifier"):
            verify(self.fixture(lambda _, w: w.update(CFBundleIdentifier="other.app.activity")))

    def test_host_must_opt_in(self):
        with self.assertRaisesRegex(ValueError, "opt into"):
            verify(self.fixture(lambda h, _: h.update(NSSupportsLiveActivities=False)))

    def test_no_key_profile_or_extra_payload(self):
        for path in (HOST + "/leak.p12", HOST + "/embedded.mobileprovision", HOST + "/server.pem",
                     "Payload/Extra.app/file", HOST + "/../escape"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                verify(self.fixture(extras=(path,)))


if __name__ == "__main__":
    unittest.main()
