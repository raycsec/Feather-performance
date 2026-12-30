"""Run on Linux for invariants and on APFS/macOS for actual extent sharing."""
import concurrent.futures
import ctypes as C
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess as sp
import sys
import tempfile
import time
import unittest
import uuid

HERE = Path(__file__).resolve().parent
CORE = HERE.parents[1] / 'Feather/Backend/Storage/BundleExtents.c'
APPLE = sys.platform == 'darwin'


class Stats(C.Structure):
    _fields_ = [('files', C.c_uint64), ('logical_bytes', C.c_uint64),
                ('already_related', C.c_uint64), ('compared_bytes', C.c_uint64)]


def lib_at(path):
    lib = C.CDLL(str(path))
    lib.feather_compact_bundle.argtypes = [C.c_char_p] * 6 + [C.c_void_p, C.c_void_p, C.c_void_p, C.POINTER(Stats)]
    lib.extent_private_bytes.argtypes = [C.c_char_p]
    lib.extent_private_bytes.restype = C.c_longlong
    return lib


def compact(lib, root, work, app='Payload/Demo.app', source='Unsigned/one/Demo.app',
            scratch='scratch', cancelled=None, progress=None):
    stats = Stats()
    args = [root / 'tmp', work, app, root / 'docs', source, scratch]
    code = lib.feather_compact_bundle(*map(os.fsencode, args), cancelled, progress, None, C.byref(stats))
    if code:
        raise OSError(code, os.strerror(code))
    return stats


def manifest(base):
    out = {}
    for p in [base, *sorted(base.rglob('*'))]:
        s = p.lstat()
        if p.is_symlink():
            payload = os.readlink(p)
        elif p.is_dir():
            payload = 'dir'
        else:
            payload = hashlib.sha256(p.read_bytes()).hexdigest()
        out[str(p.relative_to(base))] = (s.st_mode, s.st_mtime_ns, payload)
    return out


def write(p, data, mode=0o640):
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(data)
    p.chmod(mode)


class StoreTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.build = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.build.cleanup)
        for fake in (False, True):
            path = Path(cls.build.name) / ('fake.so' if fake else 'native.so')
            sp.run(['cc', '-O2', '-Wall', '-Wextra', '-Werror',
                    '-dynamiclib' if APPLE else '-shared', '-fPIC',
                    *(['-DFEATHER_EXTENT_TEST_CLONE'] if fake else []), str(CORE),
                    str(HERE / 'clone_probe.c'), '-o', str(path)], check=True)
            if fake:
                cls.fake_path, cls.fake = path, lib_at(path)
            else:
                cls.native = lib_at(path)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.a = self.root / 'docs/Unsigned/one/Demo.app'
        self.work = 'FeatherImport_' + str(uuid.uuid4())
        self.b = self.root / 'tmp' / self.work / 'Payload/Demo.app'
        for p in (self.a, self.b):
            p.mkdir(parents=True)
        self.resource = os.urandom(4 * 1024 * 1024)

    def fixture(self, base, signed):
        write(base / 'Media/data.bin', self.resource)
        # Same path and size; only the LAST chunk changes. Signing changes
        # arbitrary data, not only files under _CodeSignature.
        write(base / 'Game', b'\xcf\xfa\xed\xfe' + b'x' * 100000 +
              (b'signed..' if signed else b'original'), 0o755)
        write(base / 'Info.plist', plistlib.dumps({'CFBundleIdentifier':
              'example.signed' if signed else 'example.unsigned'}))
        write(base / 'Assets/icon', (b'R' if signed else b'r') * 12000)
        write(base / '.kept', b'unchanged' * 2000)
        # Links remain links and are not traversed, including directory links.
        (base / 'dir-link').symlink_to('../outside', target_is_directory=True)
        (base / 'file-link').symlink_to('Media/data.bin')
        write(base / 'hard-a', b'H' * 8192)
        os.link(base / 'hard-a', base / 'hard-b')
        if signed:
            write(base / '_CodeSignature/CodeResources', b'opaque seals' * 1024)
            write(base / 'embedded.mobileprovision', b'opaque profile' * 512)

    def check_pair(self, lib, native):
        self.fixture(self.a, False)
        self.fixture(self.b, True)
        (self.b / 'Media/data.bin').chmod(0o611)
        os.utime(self.b / 'Media/data.bin', ns=(1700000000123456789,) * 2)
        before, source = manifest(self.b), manifest(self.a)
        data = self.b / 'Media/data.bin'
        private = lib.extent_private_bytes(os.fsencode(data))
        t = time.monotonic()
        st = compact(lib, self.root, self.work)
        elapsed = time.monotonic() - t
        after = lib.extent_private_bytes(os.fsencode(data))
        self.assertEqual(manifest(self.b), before)
        self.assertEqual(manifest(self.a), source)
        self.assertEqual((self.b / 'hard-a').stat().st_ino, (self.b / 'hard-b').stat().st_ino)
        self.assertNotEqual(data.stat().st_ino, (self.a / 'Media/data.bin').stat().st_ino)
        self.assertFalse((self.b.parents[1] / 'scratch').exists())
        if native:
            print(f'native cloned files={st.files} logical_bytes={st.logical_bytes}; '
                  f'asset private bytes={private}->{after}; elapsed={elapsed:.4f}s')
        # macOS CI uses APFS. A native miss there is a failing test, not a pass.
        if APPLE or not native or st.files:
            self.assertGreaterEqual(st.files, 2)
            self.assertGreaterEqual(st.logical_bytes, len(self.resource))
        if native and APPLE and private > 0 and after >= 0:
            self.assertLess(after, private)
        with data.open('r+b') as f:
            f.write(b'MODIFIED')
        self.assertEqual(manifest(self.a), source)
        shutil.rmtree(self.a)
        self.assertEqual(data.read_bytes()[8:], self.resource[8:])

    def test_native_unsigned_to_signed_tree(self):
        self.check_pair(self.native, True)

    def test_portable_verified_snapshot_path(self):
        self.check_pair(self.fake, False)

    @unittest.skipUnless(shutil.which('openssl'), 'OpenSSL not installed')
    def test_signed_resource_manifest_remains_verifiable(self):
        # A real detached CMS signature over our own fixture manifest, not an
        # Apple code signature or assertion of app installability.
        self.fixture(self.a, False)
        self.fixture(self.b, True)
        cert, key = self.root / 'fixture.pem', self.root / 'ephemeral.key'
        def openssl(*args):
            sp.run(['openssl', *map(str, args)], check=True, capture_output=True)
        openssl('req', '-new', '-x509', '-subj', '/CN=Extent Fixture', '-nodes',
                '-newkey', 'rsa:2048', '-days', '1', '-keyout', key, '-out', cert)
        seals = self.b / '_CodeSignature/CodeResources'
        signature = self.b / '_CodeSignature/Fixture.cms'
        files = ['Media/data.bin', 'Game', 'Info.plist', 'Assets/icon', 'embedded.mobileprovision']
        def hashes():
            return {name: hashlib.sha256((self.b / name).read_bytes()).digest() for name in files}
        seals.write_bytes(plistlib.dumps(hashes()))
        openssl('cms', '-sign', '-binary', '-in', seals, '-signer', cert, '-inkey', key,
                '-outform', 'DER', '-out', signature)
        def verify():
            openssl('cms', '-verify', '-binary', '-inform', 'DER', '-in', signature,
                    '-content', seals, '-CAfile', cert, '-out', os.devnull)
            self.assertEqual(plistlib.loads(seals.read_bytes()), hashes())
        verify()
        expected = manifest(self.b)
        self.assertGreater(compact(self.fake, self.root, self.work).files, 0)
        self.assertEqual(manifest(self.b), expected)
        verify()

    def test_signed_to_signed_concurrent_stages(self):
        self.fixture(self.a, True)
        # Two previously signed versions have different seals, Mach-O, and assets.
        jobs = []
        for i in range(4):
            work = f'FeatherSigning_{uuid.uuid4()}'
            b = self.root / 'tmp' / work / 'Demo.app'
            self.fixture(b, True)
            for name in ('Game', 'Assets/icon', '_CodeSignature/CodeResources', 'embedded.mobileprovision'):
                with (b / name).open('r+b') as f:
                    f.seek(-1, 2)
                    f.write(bytes([i]))
            jobs.append((work, b, manifest(b)))
        with concurrent.futures.ThreadPoolExecutor(4) as ex:
            results = list(ex.map(lambda x: compact(self.fake, self.root, x[0], 'Demo.app'), jobs))
        for (_, b, before), st in zip(jobs, results):
            self.assertGreaterEqual(st.files, 2)
            self.assertEqual(before, manifest(b))
        shutil.rmtree(jobs[0][1])
        self.assertEqual(jobs[2][2], manifest(jobs[2][1]))

    def test_no_space_corrupt_clone_or_cancel_are_misses(self):
        self.fixture(self.a, False)
        self.fixture(self.b, False)
        pre = manifest(self.b)
        for fault in ('full', 'corrupt'):
            os.environ['FEATHER_TEST_CLONE'] = fault
            try:
                st = compact(self.fake, self.root, self.work)
            finally:
                del os.environ['FEATHER_TEST_CLONE']
            self.assertEqual(st.files, 0)
            self.assertEqual(pre, manifest(self.b))
        cancel = C.CFUNCTYPE(C.c_int, C.c_void_p)(lambda _: 1)
        self.assertEqual(compact(self.fake, self.root, self.work, cancelled=cancel).files, 0)
        self.assertEqual(pre, manifest(self.b))

    def test_existing_scratch_unsafe_paths_and_symlinks_are_untouched(self):
        self.fixture(self.a, True)
        self.fixture(self.b, True)
        external = self.root / 'external'
        self.fixture(external, False)
        before = manifest(external)
        (self.b / 'Media' / 'unexpected').symlink_to(external / 'Media/data.bin')
        link = self.root / 'docs/linked'
        link.symlink_to(external, target_is_directory=True)
        self.assertEqual(compact(self.fake, self.root, self.work, source='linked/Media').files, 0)
        self.assertEqual(compact(self.fake, self.root, self.work, app='../../external').files, 0)
        scratch = self.b.parents[1] / 'scratch'
        scratch.symlink_to(external, target_is_directory=True)
        self.assertEqual(compact(self.fake, self.root, self.work).files, 0)
        self.assertTrue(scratch.is_symlink())
        self.assertEqual(manifest(external), before)

    def test_bounded_parallelism_and_factual_progress(self):
        files = 65
        for i in range(files):
            for base in (self.a, self.b):
                write(base / f'file-{i}', b'asset' * 2000)
        # A skipped, too-small file is not part of the denominator.
        write(self.b / 'tiny', b'x')
        pre = manifest(self.b)
        rows = []
        callback = C.CFUNCTYPE(None, C.c_void_p, C.c_int64, C.c_int64)(
            lambda _, processed, total: rows.append((processed, total)))
        self.fake.extent_reset_peak()
        os.environ['FEATHER_TEST_CLONE'] = 'slow'
        try:
            stats = compact(self.fake, self.root, self.work, progress=callback)
        finally:
            del os.environ['FEATHER_TEST_CLONE']
        self.assertEqual(stats.files, files)
        self.assertEqual(self.fake.extent_peak(), 2)
        self.assertEqual(rows[:2], [(0, 0), (0, files)])
        self.assertEqual(rows[-1], (files, files))
        self.assertEqual(rows[1:], sorted(rows[1:]))
        self.assertEqual(manifest(self.b), pre)
        print('two concurrent file workers confirmed; final file count 65/65')

    @unittest.skipUnless(shutil.which('swiftc'), 'Swift compiler required for boundary integration')
    def test_swift_hooks_for_import_and_signing(self):
        core, shim = self.root / 'core.o', self.root / 'shim.o'
        runner = self.root / 'swift-store'
        sp.run(['cc', '-O2', '-c', '-DFEATHER_EXTENT_TEST_CLONE', str(CORE), '-o', str(core)], check=True)
        sp.run(['cc', '-O2', '-c', str(HERE / 'clone_probe.c'), '-o', str(shim)], check=True)
        sp.run(['swiftc', '-swift-version', '5', '-parse-as-library', '-module-cache-path',
                str(self.root / 'swift-cache'), '-import-objc-header', str(CORE.with_suffix('.h')),
                str(CORE.with_name('BundleExtentStore.swift')), str(HERE / 'flow.swift'),
                str(core), str(shim), '-o', str(runner)], check=True)
        sp.run([str(runner)], env={**os.environ, 'EXTENT_FIXTURE_DOCS': str(self.root / 'docs')}, check=True)

    @unittest.skipIf(APPLE or not hasattr(os, 'setxattr'), 'Linux xattr API')
    def test_unknown_xattr_is_not_overwritten(self):
        for p in (self.a, self.b):
            write(p / 'x', self.resource)
        os.setxattr(self.b / 'x', 'user.feather.test', b'version-local')
        self.assertEqual(compact(self.fake, self.root, self.work).files, 0)
        self.assertEqual(os.getxattr(self.b / 'x', 'user.feather.test'), b'version-local')

    def test_crash_after_clone_before_publish(self):
        self.fixture(self.a, False)
        self.fixture(self.b, False)
        original = manifest(self.b)
        p = sp.run([sys.executable, __file__, 'simulate-crash', str(self.fake_path),
                    str(self.root), self.work], env={**os.environ, 'FEATHER_TEST_CLONE': 'crash'})
        self.assertEqual(p.returncode, 42)
        self.assertEqual(manifest(self.b), original)
        self.assertTrue(list((self.b.parents[1] / 'scratch').glob('candidate*')))
        # Only a private, disposable job directory contains the orphan.
        self.assertGreaterEqual(compact(self.fake, self.root, self.work, scratch='new-job-scratch').files, 2)

    @unittest.skipUnless(APPLE, 'Apple codesign and SDK required')
    def test_real_adhoc_apple_signature_verified_after_native_cloning(self):
        # A real, freshly signed macOS bundle. No borrowed signing material.
        app = self.a
        macos = app / 'Contents/MacOS'
        macos.mkdir(parents=True)
        write(app / 'Contents/Info.plist', plistlib.dumps(
            {'CFBundleIdentifier': 'org.feather.fixture', 'CFBundleExecutable': 'Demo',
             'CFBundleName': 'Demo', 'CFBundleVersion': '1', 'CFBundlePackageType': 'APPL'}))
        write(app / 'Contents/Resources/large.bin', self.resource)
        sp.run(['cc', '-x', 'c', '-', '-o', str(macos / 'Demo')], input=b'int main(void){return 0;}', check=True)
        sp.run(['codesign', '--force', '--sign', '-', str(app)], check=True)
        # Use independent writes so this actually exercises the deduplicator.
        def independent(src, dst):
            Path(dst).write_bytes(Path(src).read_bytes())
            shutil.copystat(src, dst)
            return dst
        shutil.copytree(app, self.b, dirs_exist_ok=True, copy_function=independent)
        sp.run(['codesign', '--verify', '--strict', str(self.b)], check=True)
        pre = manifest(self.b)
        self.assertGreaterEqual(compact(self.native, self.root, self.work).files, 1)
        self.assertEqual(manifest(self.b), pre)
        sp.run(['codesign', '--verify', '--strict', str(self.b)], check=True)


if __name__ == '__main__':
    if sys.argv[1:2] == ['simulate-crash']:
        compact(lib_at(sys.argv[2]), Path(sys.argv[3]), sys.argv[4])
        sys.exit(1)
    unittest.main()
