"""Fast identity/byte and normal ABI controls; actual SDK + compiled app gate runs separately on Apple CI."""
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch
import package as p


class PackageTests(unittest.TestCase):
    def test_only_same_locked_vendor(self):
        self.assertEqual(p.prepare.REV, '0a6149bff4fb00921ce0ec1811f726b166638095')
        self.assertEqual(p.prepare.VERSION, '3.6.5000')
        p.prepare.lockpins(p.ROOT)
        self.assertIn('exact: "3.6.5000"', (p.ROOT/'SigningReviewKit/Package.swift').read_text())
        self.assertEqual(len(set(i[0] for i in p.SDK.values())), 3)

    def test_wrong_or_duplicate_library_is_not_single_embedded_dependency(self):
        with tempfile.TemporaryDirectory() as d:
            for idx, entries in enumerate([['Other.framework/Other'], [p.FRAME, 'PlugIns/Widget.appex/'+p.FRAME]]):
                path = Path(d) / (str(idx)+'.ipa')
                with zipfile.ZipFile(path,'w') as z:
                    for name in entries: z.writestr(p.HOST+name, b'x')
                with self.assertRaisesRegex(ValueError, 'missing/duplicate'): p.ipa(path)

    def test_missing_required_identity_abi_is_not_accepted(self):
        image = {'filetype':6}
        framework = (image, [], [p.INSTALL], 12<<16, {b'_PKCS12_parse'}, set())
        host = ({'filetype':2}, [p.INSTALL], [], 0, set(), {b'_PKCS12_parse', b'_X509_check_private_key'})
        with patch.object(p,'mach_symbols',side_effect=[framework, host]):
            with self.assertRaisesRegex(ValueError,'unresolved'): p.verify_clients(b'framework',b'app')
        host[-1].discard(b'_X509_check_private_key')
        with patch.object(p,'mach_symbols',side_effect=[framework,host]):
            with self.assertRaisesRegex(ValueError,'missing normal'): p.verify_clients(b'framework',b'app')


if __name__ == '__main__':
    unittest.main()
