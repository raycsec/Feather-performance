"""Offline native archive boundary. Caller supplies pinned minizip. No UI, CAS, identity or network."""
import ctypes as c
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import zipfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root/'Tests/SimulatorUI'))
from seed import fixture


def check(dependency, tmp):
    for line in (root/'Tests/ArchiveIO/minizip.sha256').read_text().splitlines():
        wanted, name = line.split('  ', 1)
        if hashlib.sha256((dependency/name).read_bytes()).hexdigest() != wanted:
            raise ValueError('unpinned local minizip')
    io = root/'Feather/Utilities/ArchiveIO'
    library = tmp/'probe.so'
    subprocess.run(['cc', '-std=gnu11', '-O2', '-fPIC', '-shared', str(io/'FeatherArchiveIO.c'),
                    '-I'+str(dependency/'include'), *[str(dependency/(x+'.c')) for x in ('ioapi','zip','unzip')],
                    '-pthread', '-lz', '-o', str(library)], check=True)
    native = c.CDLL(str(library))
    parser = c.CFUNCTYPE(c.c_int32, c.c_void_p, c.c_void_p, c.c_uint32, c.c_void_p, c.c_uint32)

    @parser
    def parse(_ctx, data, size, buffer, cap):
        # Fixture metadata callback only. The native reader checks member layout and CRC.
        try:
            pl = plistlib.loads(c.string_at(data, size))
            exe = pl['CFBundleExecutable'].encode() + b'\x00'
            if pl['CFBundlePackageType'] != 'APPL' or not pl['CFBundleIdentifier'] or len(exe) > cap:
                return 0
            c.memmove(buffer, exe, len(exe))
            return 1
        except (ValueError, KeyError, TypeError):
            return 0

    native.FARProbeDocument.argtypes = [c.c_int, parser, c.c_void_p, c.c_void_p]
    native.FARExtractIPA.argtypes = [c.c_char_p, c.c_char_p, c.c_uint64, c.c_uint64, c.c_void_p, c.c_void_p]
    # (probe result, subsequent extraction result when admitted): 9=no app, 10=multiple, 7=CRC.
    expected = {'One.IPA': (0, 0), 'One.TIPA': (0, 0), 'One.ZIP': (0, 0), 'Renamed.blob': (0, 0),
                'Unrelated.zip': (9, None), 'Multiple.ipa': (10, None), 'BadCRC.zip': (0, 7)}
    for name, (probe, extract) in expected.items():
        item = tmp/name
        if name == 'Unrelated.zip':
            with zipfile.ZipFile(item, 'x') as f:
                f.writestr('ordinary.txt', b'just a document')
        else:
            fixture(item, ['Own', 'Second'] if name == 'Multiple.ipa' else ['Own'], corrupt=name == 'BadCRC.zip')
        before = item.read_bytes()
        with item.open('rb') as fp:
            actual = native.FARProbeDocument(fp.fileno(), parse, None, None)
        if actual != probe:
            raise ValueError(f'{name}: probe returned {actual}, required {probe}')
        if extract is not None:
            out = tmp/(name+'.work')
            out.mkdir()
            actual = native.FARExtractIPA(os.fsencode(item), os.fsencode(out), 0, 0, None, None)
            if actual != extract:
                raise ValueError(f'{name}: integrity returned {actual}, required {extract}')
        if before != item.read_bytes():
            raise ValueError('source bytes modified')
    print('PASS: seven synthetic cases; native ZIP reader distinguishes unrelated, multiple apps and post-probe CRC failure; sources unchanged.')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit('usage: fixture_check.py /path/to/pinned/Zip/minizip')
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(sys.argv[1]), Path(tmp))
