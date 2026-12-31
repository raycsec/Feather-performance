"""Read-only attestation of Feather's single dynamically linked OpenSSL SDK, not a trust/installation test."""
import argparse
import hashlib
import io
import json
import plistlib
import re
import struct
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Tests/Integration'))
import macho
sys.path.insert(0, str(ROOT / 'Tests/SimulatorProbeInputs'))
import prepare

INSTALL = '@rpath/OpenSSL.framework/OpenSSL'
HOST = 'Payload/Feather.app/'
FRAME = 'Frameworks/OpenSSL.framework/OpenSSL'
DEVICE = 'ios-arm64'
DEVICE_SECTIONS = 'a29e9bb1bd6b47a522567eb8ab3f7e5a114c27037ced38466b760e6812d609b7'
SDK = {
    DEVICE: ('9a20680c83cb62bdb2634091820a9d6d693d665d1099b4ade54b4cdf4f4d22d0', 'ios', None, {'arm64'}),
    'ios-arm64_x86_64-simulator': ('7d6af709638c46d07dfea779b0e842f83cf8fa64bf75b73700939a89c6847faf', 'ios', 'simulator', {'x86_64', 'arm64'}),
    'macos-arm64_x86_64': ('571d00747432c84735f0f4530b6b6056133a9824dc008c06e0cd43a381132d9f', 'macos', None, {'x86_64', 'arm64'}),
}
ARM64 = 0x100000c
LOAD_DYLIB = {0xc, 0x80000018, 0x8000001f, 0x80000023, 0x20}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def attest_checkout(checkout):
    prepare.lockpins(ROOT)
    require(subprocess.check_output(['git', '-C', checkout, 'rev-parse', 'HEAD'], text=True).strip() == prepare.REV, 'wrong SwiftPM checkout revision')
    require(not subprocess.check_output(['git', '-C', checkout, 'status', '--porcelain', '--untracked-files=no', '--', 'Package.swift', 'Frameworks/OpenSSL.xcframework']), 'changed SDK files')
    sdk = checkout / 'Frameworks/OpenSSL.xcframework'
    slices = plistlib.loads((sdk/'Info.plist').read_bytes())['AvailableLibraries']
    result = {}
    for key, (digest, os_name, variant, archs) in SDK.items():
        matches = [s for s in slices if s['LibraryIdentifier'] == key]
        require(len(matches) == 1, 'missing/duplicate SDK slice: ' + key)
        s = matches[0]
        require(s.get('SupportedPlatform') == os_name and s.get('SupportedPlatformVariant') == variant and
                set(s['SupportedArchitectures']) == archs and s['LibraryPath'] == 'OpenSSL.framework', 'wrong SDK slice: ' + key)
        framework = sdk/key/'OpenSSL.framework'
        binary = framework/'OpenSSL'
        require(binary.resolve().is_relative_to(framework.resolve()), 'framework symlink escapes package')
        data = binary.read_bytes()
        require(sha(data) == digest, 'SDK binary hash mismatch: ' + key)
        headers = (framework/'Headers/opensslv.h').read_text()
        require(all(re.search(r'^#\s*define OPENSSL_VERSION_' + n + r'\s+' + v + r'\s*$', headers, re.M)
                    for n, v in [('MAJOR', '3'), ('MINOR', '6'), ('PATCH', '5')]), 'unexpected SDK version header')
        result[key] = {'sha256': digest, 'bytes': len(data), 'architectures': sorted(archs)}
    return result


def mach_symbols(data):
    """Count/compare symbol names using Mach-O's ordinary two-level namespace; no execution."""
    images = macho.inspect(io.BytesIO(data), len(data), True)
    require(len(images) == 1 and images[0]['cpu'] == ARM64 and data[:4] == b'\xcf\xfa\xed\xfe', 'expected thin arm64 image')
    count, command_bytes = struct.unpack_from('<II', data, 16)
    commands = memoryview(data)[32:32+command_bytes]
    cursor = 0
    libs, names, tables, platforms = [], [], [], []
    for _ in range(count):
        cmd, size = struct.unpack_from('<II', commands, cursor)
        part = commands[cursor:cursor+size]
        if cmd == 0xd or cmd in LOAD_DYLIB:
            require(size >= 24, 'invalid dylib command')
            off = struct.unpack_from('<I', part, 8)[0]
            require(24 <= off < size and 0 in part[off:], 'invalid dylib name')
            name = bytes(part[off:]).partition(b'\0')[0].decode('utf8')
            (names if cmd == 0xd else libs).append(name)
        elif cmd == 0x2:
            require(size == 24, 'invalid symbol table command')
            tables.append(struct.unpack_from('<IIII', part, 8))
        elif cmd == 0x32:
            require(size >= 24, 'invalid platform command')
            platforms.append(struct.unpack_from('<II', part, 8))
        cursor += size
    require(len(tables) == 1 and len(platforms) == 1 and platforms[0][0] == 2, 'expected iPhoneOS symbol/platform table')
    symoff, count, stroff, strsize = tables[0]
    require(symoff + count * 16 <= len(data) and stroff + strsize <= len(data), 'symbol table outside image')
    defined, imports = set(), set()
    for i in range(count):
        s, kind, _, desc = struct.unpack_from('<IBBH', data, symoff+16*i)
        if kind & 0xe0 or not kind & 1:
            continue
        form, ordinal = kind & 0x0e, (desc >> 8) & 255
        if form != 0xe and not (form == 0 and 1 <= ordinal <= len(libs) and libs[ordinal-1] == INSTALL):
            continue
        require(s < strsize, 'symbol string outside table')
        start = stroff+s
        end = data.find(b'\0', start, stroff+strsize)
        require(end >= start, 'unterminated symbol')
        (defined if form == 0xe else imports).add(data[start:end])
    return images[0], libs, names, platforms[0][1], defined, imports


def verify_clients(framework, executable):
    image, _, ids, minimum, exported, _ = mach_symbols(framework)
    require(image['filetype'] == 6 and ids == [INSTALL] and minimum == 12 << 16, 'incorrect device framework install name or minimum OS')
    host, linked, _, _, _, imported = mach_symbols(executable)
    require(host['filetype'] == 2 and linked.count(INSTALL) == 1 and bool(imported), 'app does not import the expected single framework')
    require({b'_PKCS12_parse', b'_X509_check_private_key'} <= imported, 'missing normal PKCS#12 / identity validation ABI')
    require(imported <= exported, 'unresolved imported OpenSSL ABI symbols: '+', '.join(sorted(n.decode('ascii', 'replace') for n in imported-exported)[:5]))
    return image, {'directOpenSSLSymbols': len(imported), 'allDirectImportsExported': True}


def ipa(path, expected=DEVICE_SECTIONS):
    with zipfile.ZipFile(path) as z:
        infos = z.infolist()
        files = {i.filename for i in infos}
        require(len(infos) == len(files), 'duplicate packaged item')
        members = {p for p in files if p.endswith('/OpenSSL.framework/OpenSSL')}
        require(members == {HOST+FRAME}, 'missing/duplicate embedded OpenSSL')
        for p in (HOST+FRAME, HOST+'Feather'):
            require(0 < z.getinfo(p).file_size <= 256 << 20, 'unexpected package image size')
        notice = 'OpenSSL-Third-Party-License.txt'
        require(z.read(HOST + notice) == (ROOT/'Feather/Resources'/notice).read_bytes(), 'missing/changed packaged vendor notice')
        image, data = verify_clients(z.read(HOST+FRAME), z.read(HOST+'Feather'))
        require(image['section_sha256'] == expected and image['section_count'] == 11, 'packaged framework sections are not pinned 3.6.5 code')
        require(not image['has_lc_code_signature'], 'IPA framework not from verified unsigned output')
        return {**data, 'frameworkSectionSHA256': image['section_sha256'], 'frameworkCount': len(members),
                'deviceExecution': 'not tested; this is compiled binary evidence'}


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--spm', type=Path, required=True)
    p.add_argument('--ipa', type=Path, required=True)
    p.add_argument('--result', type=Path, required=True)
    args = p.parse_args()
    hits = list((args.spm/'checkouts').glob('*/Frameworks/OpenSSL.xcframework/Info.plist'))
    require(len(hits) == 1, 'expected one resolved OpenSSL SDK')
    data = {'source': subprocess.check_output(['git', '-C', ROOT, 'rev-parse', 'HEAD'], text=True).strip(),
            'dependency': prepare.REV, 'sdkSlices': attest_checkout(hits[0].parents[2]), 'packaged': ipa(args.ipa)}
    with args.result.open('x') as out:
        json.dump(data, out, sort_keys=True, indent=2); out.write('\n')
    print(json.dumps(data, sort_keys=True))

if __name__ == '__main__':
    main()
