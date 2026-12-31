import os
from pathlib import Path
import tempfile
import unittest
from fixture import GIB, generate, evidence, freeze

class SyntheticFixtureTest(unittest.TestCase):
    def test_new_only_and_nested(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "new"
            app = generate(root)
            freeze(app)
            try:
                rows = evidence(app)
                self.assertIn("PlugIns/Deep.appex/Frameworks/Bar.framework/Bar", rows)
                self.assertEqual(rows["Resources/Repeat-1.bin"]["sha256"],
                                 rows["Resources/Repeat-2.bin"]["sha256"])
                self.assertEqual(rows["Resources/Empty.bin"]["bytes"], 0)
                self.assertFalse(rows["Fixture"]["mode"] & 0o222)
                with self.assertRaises(FileExistsError):
                    generate(root)
                self.assertEqual(rows, evidence(app))
            finally:
                # Restore permissions on disposable synthetic files only.
                for d, _, _ in os.walk(app):
                    Path(d).chmod(0o700)

    def test_sparse_20_30_gib_sizes_and_sentinel(self):
        for n in (20, 30):
            with self.subTest(gib=n), tempfile.TemporaryDirectory() as temp:
                app = generate(Path(temp) / "new", n)
                p = app / "Resources/Large-Sparse.bin"
                st = p.stat()
                self.assertEqual(st.st_size, n * GIB + 17)
                self.assertLess(st.st_blocks * 512, 1 << 20)
                samples = evidence(app)["Resources/Large-Sparse.bin"]
                self.assertEqual(samples["bytes"], n * GIB + 17)
                self.assertTrue(bytes.fromhex(samples["last32"]).endswith(b"P3-TAIL!"))
                self.assertNotIn("sha256", samples)

if __name__ == "__main__":
    unittest.main()
