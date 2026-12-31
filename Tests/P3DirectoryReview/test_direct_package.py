"""Independent directory->temporary IPA tests for the native one-use producer."""
import ctypes as c
import errno
import hashlib
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import time
import unittest
import zipfile
from fixture import generate, evidence, freeze
from test_tree_integration import Progress, Cancel, root, csource

dep = os.environ.get("MINIZIP_DIR")

@unittest.skipUnless(dep, "set MINIZIP_DIR to existing pinned Zip 2.1.2 minizip source")
class DirectPackage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory()
        output = Path(cls.build.name) / "run.so"
        dependency = Path(dep)
        for row in (root / "Tests/ArchiveIO/minizip.sha256").read_text().splitlines():
            digest, name = row.split("  ", 1)
            assert hashlib.sha256((dependency / name).read_bytes()).hexdigest() == digest
        src = root / "Feather"
        subprocess.run([os.environ.get("CC", "cc"), "-shared", "-fPIC", "-O2",
                        "-I" + str(dependency / "include"), str(csource),
                        str(src / "Backend/ExternalRun/ExternalRun.c"),
                        str(src / "Utilities/SignaturePresence/FPSignaturePresence.c"),
                        str(dependency / "zip.c"), str(dependency / "ioapi.c"),
                        "-lz", "-o", str(output)], check=True)
        cls.lib = l = c.CDLL(str(output))
        l.fe_app_tree_open.argtypes = [c.c_char_p, c.POINTER(c.c_void_p), c.c_void_p, c.c_void_p]
        l.fe_app_tree_close.argtypes = [c.c_void_p]
        l.fe_app_tree_bytes.argtypes = [c.c_void_p]
        l.fe_app_tree_bytes.restype = c.c_uint64
        l.fe_run_check_signed_candidate.argtypes = [c.c_void_p, c.c_void_p, c.c_void_p]
        l.fe_run_check_unencrypted.argtypes = [c.c_void_p, c.c_void_p, c.c_void_p]
        l.fe_run_package.argtypes = [c.c_void_p, c.c_char_p, c.c_char_p, c.c_uint64,
                                     c.c_int, c.c_void_p, c.c_void_p, c.c_void_p]
    @classmethod
    def tearDownClass(cls):
        cls.build.cleanup()
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.app = generate(Path(self.tmp.name) / "input")
        self.out = Path(self.tmp.name) / "owned"
        self.out.mkdir(mode=0o700)
        self.tree = c.c_void_p()
    def open(self):
        self.assertEqual(self.lib.fe_app_tree_open(os.fsencode(self.app), c.byref(self.tree), None, None), 0)
        self.addCleanup(self.lib.fe_app_tree_close, self.tree)
    def package(self, reserve=0, compression=1, stop=None, progress=None):
        return self.lib.fe_run_package(self.tree, os.fsencode(self.app.name), os.fsencode(self.out),
                                       reserve, compression, stop, progress, None)
    def test_exact_nested_archive_no_source_change(self):
        (self.app / "Resources/场景.音声").write_bytes(b"own-content")
        (self.app / "Resources/e\u0301.txt").write_bytes(b"decomposed-name")
        before = evidence(self.app)
        self.open()
        self.assertEqual(self.package(), 0)
        self.assertEqual([p.name for p in self.out.iterdir()], ["Package.ipa"])
        with zipfile.ZipFile(self.out / "Package.ipa") as z:
            self.assertIsNone(z.testzip())
            prefix = "Payload/" + self.app.name + "/"
            expected = {prefix + p for p, v in before.items() if "bytes" in v}
            self.assertEqual(expected, {n for n in z.namelist() if not n.endswith("/")})
            for n in expected:
                path = n.removeprefix(prefix)
                self.assertEqual(hashlib.sha256(z.read(n)).hexdigest(), before[path]["sha256"])
                if not n.isascii(): self.assertTrue(z.getinfo(n).flag_bits & 0x800)
        self.assertEqual(before, evidence(self.app))
    @unittest.skipUnless(os.environ.get("FEATHER_P3_FULL_SPARSE") == "1",
                         "opt-in: actually stream 50 GiB logical data")
    def test_sparse_zip64_full_stream_20_and_30(self):
        for gib in (20, 30):
            with self.subTest(gib=gib), tempfile.TemporaryDirectory() as temp:
                app = generate(Path(temp) / "input", gib)
                before = evidence(app)
                source_blocks = sum(p.stat().st_blocks * 512 for p in app.rglob("*"))
                workspace = Path(temp) / "owned"
                workspace.mkdir(mode=0o700)
                tree = c.c_void_p()
                self.assertEqual(self.lib.fe_app_tree_open(os.fsencode(app), c.byref(tree), None, None), 0)
                last = [0, 0]
                @Progress
                def progress(_, done, total):
                    # C->Python bridge observes every callback; never accumulate an unbounded list.
                    if done >= last[0]:
                        last[:] = [done, total]
                    else:
                        last[:] = [-1, 0]
                start = time.monotonic()
                try:
                    self.assertEqual(self.lib.fe_run_package(tree, os.fsencode(app.name),
                        os.fsencode(workspace), 8 << 20, 1, None, progress, None), 0)
                    expected = self.lib.fe_app_tree_bytes(tree)
                    self.assertEqual(last, [expected, expected])
                finally:
                    self.lib.fe_app_tree_close(tree)
                stream_elapsed = time.monotonic() - start
                package = workspace / "Package.ipa"
                name = "Payload/" + app.name + "/Resources/Large-Sparse.bin"
                with zipfile.ZipFile(package) as z:
                    member = z.getinfo(name)
                    self.assertEqual(member.file_size, (gib << 30) + 17)
                    # This seeks by decompressing the stream and reads through EOF,
                    # which invokes ZipExtFile's CRC verification. No expanded file.
                    with z.open(member) as f:
                        self.assertEqual(f.read(32), b"\0" * 32)
                        f.seek(-32, os.SEEK_END)
                        self.assertTrue(f.read(32).endswith(b"P3-TAIL!"))
                self.assertEqual((app / "Resources/Large-Sparse.bin").stat().st_size, (gib << 30) + 17)
                self.assertEqual(before, evidence(app))
                print(f"SPARSE {gib} GiB: logical input={expected}; temporary IPA={package.stat().st_size}; "
                      f"source allocated={source_blocks}; archive allocated={package.stat().st_blocks*512}; "
                      f"producer elapsed={stream_elapsed:.3f}s; logical MiB/s={expected/(1<<20)/stream_elapsed:.1f}",
                      flush=True)

    def test_writable_stage_modes_do_not_leak_into_zip(self):
        # Different owned tree stands in for private signing output. No real key or signer.
        self.open()
        private = generate(Path(self.tmp.name) / "new")
        rel = "Resources/Repeat-1.bin"
        (private / rel).chmod(0o600)
        (private / rel).write_bytes(b"new staged payload")
        changed = c.c_void_p()
        self.assertEqual(self.lib.fe_app_tree_open(os.fsencode(private),c.byref(changed),None,None),0)
        self.addCleanup(self.lib.fe_app_tree_close,changed)
        run = self.lib.fe_run_package_staged
        run.argtypes = [c.c_void_p, c.c_void_p, c.c_char_p, c.c_char_p, c.c_uint64,
                        c.c_int, c.c_void_p, c.c_void_p, c.c_void_p]
        self.assertEqual(run(changed,self.tree,os.fsencode(self.app.name),os.fsencode(self.out),0,1,None,None,None),0)
        with zipfile.ZipFile(self.out / "Package.ipa") as z:
            name = "Payload/" + self.app.name + "/" + rel
            self.assertEqual(z.read(name),b"new staged payload")
            self.assertEqual(z.getinfo(name).external_attr >> 16, (self.app / rel).stat().st_mode)

    def test_cancel_no_partial_archive(self):
        before = evidence(self.app)
        self.open()
        stopped = False
        @Cancel
        def stop(_):
            return int(stopped)
        @Progress
        def progress(_, done, total):
            nonlocal stopped
            if done: stopped = True
        self.assertEqual(self.package(stop=stop, progress=progress), errno.ECANCELED)
        self.assertEqual(list(self.out.iterdir()), [])
        self.assertEqual(before, evidence(self.app))
    def test_mutated_generation_has_no_published_archive(self):
        self.open()
        changed = False
        @Progress
        def progress(_, done, total):
            nonlocal changed
            if done and not changed:
                changed = True
                (self.app / "Resources/Repeat-2.bin").write_bytes(b"changed by fixture")
        self.assertNotEqual(self.package(progress=progress), 0)
        self.assertTrue(changed)
        self.assertEqual(list(self.out.iterdir()), [])

    def test_second_fat_slice_encrypted_rejected(self):
        plain = struct.pack("<8I", 0xfeedfacf, 0x0100000c, 0, 2, 0, 0, 0, 0)
        encrypted = struct.pack(">8I6I", 0xfeedfacf, 0x0100000c, 0, 2, 1, 24, 0, 0,
                                0x2C, 24, 56, 0, 1, 0)
        fat = struct.pack(">II5I5I", 0xcafebabe, 2,
                          0x0100000c, 0, 4096, len(plain), 12,
                          0x0100000c, 0, 8192, len(encrypted), 12)
        data = fat.ljust(4096, b"\0") + plain
        data = data.ljust(8192, b"\0") + encrypted
        (self.app / "PlugIns/Deep.appex/Extension").write_bytes(data)
        self.open()
        self.assertNotEqual(self.lib.fe_run_check_unencrypted(self.tree, None, None), 0)

    def test_unsigned_non_encrypted_tree_is_not_a_virtual_install_candidate(self):
        self.open()
        self.assertEqual(self.lib.fe_run_check_unencrypted(self.tree, None, None), 0)
        self.assertEqual(self.lib.fe_run_check_signed_candidate(self.tree, None, None), errno.ENOTSUP)
        self.assertFalse(list(self.out.iterdir()))

    def test_structural_candidate_root_does_not_hide_unsigned_nested_code(self):
        # Reuse the longstanding parser-only, non-trusting inert header fixture.
        # It has no executable entry point or genuine signature; never install it.
        import runpy
        fake_header=runpy.run_path(str(root/'Tests/SignaturePresence/test_presence.py'))["example"]()
        (self.app/"Fixture").write_bytes(fake_header)
        before=evidence(self.app)
        self.open()
        self.assertEqual(self.lib.fe_run_check_unencrypted(self.tree,None,None),0)
        self.assertEqual(self.lib.fe_run_check_signed_candidate(self.tree,None,None),errno.ENOTSUP)
        self.assertEqual(list(self.out.iterdir()),[])
        self.assertEqual(before,evidence(self.app))

    def test_all_install_representations_check_candidate_before_creating_output(self):
        # Wiring check complements the negative native fixture above. Ordinary
        # import and the general archive writer still support unsigned content.
        swift=(root/"Feather/Backend/ExternalRun/ExternalRun.swift").read_text()
        virtual=(root/"Feather/Backend/Server/VirtualOTAByteSource.swift").read_text()
        method=swift.split("private static func makeIPA(",1)[1].split("private static func signed(",1)[0]
        for tree,writer in [("tree","fe_run_package_staged("),("source.tree","fe_run_package(")]:
            self.assertLess(method.index(f"requireInstallCandidate({tree},"),method.index(writer))
        self.assertLess(virtual.index("ExternalRun.requireInstallCandidate(active,"),virtual.index("fe_vzip_create_staged("))
        gate=swift.split("static func requireInstallCandidate(",1)[1].split("private static func makeIPA(",1)[0]
        self.assertIn("requireCandidate:true",gate); self.assertIn("fe_run_check_signed_candidate(tree,",gate)

    def test_space_reserve_refusal(self):
        self.open()
        self.assertEqual(self.package(reserve=(1 << 64) - 1), errno.ENOSPC)
        self.assertEqual(list(self.out.iterdir()), [])
    def test_nested_encrypted_header_rejected(self):
        # Only a synthetic Mach-O encryption command, no protected bytes or key.
        encrypted = struct.pack("<8I6I", 0xfeedfacf, 0x0100000c, 0, 2, 1, 24, 0, 0,
                                0x2C, 24, 56, 0, 1, 0)
        (self.app / "PlugIns/Deep.appex/Extension").write_bytes(encrypted)
        self.open()
        self.assertNotEqual(self.lib.fe_run_check_unencrypted(self.tree, None, None), 0)

if __name__ == "__main__":
    unittest.main()
