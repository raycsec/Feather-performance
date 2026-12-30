"""Tiny synthetic ZIP64 packages. The bytes go into the real production reader."""
import pathlib, sys, zipfile
root = pathlib.Path(sys.argv[1])
root.mkdir()
zipfile.ZIP64_LIMIT = 1  # include ZIP64 central offsets, EOCD and locator, not a filename label
main = 'Payload/Demo.app/'
marker = b'fixture-info-bytes-to-check-crc'
fixtures = {
    'missingApp': [('readme.txt', b'no application here')],
    'multipleApps': [(main + 'Info.plist', marker), ('Payload/Other.app/Info.plist', marker)],
    'packageLayout': [('wrapper/' + main + 'Info.plist', marker)],
    'missingInfo': [(main + 'Demo', b'fixture only')],
    'invalidInfo': [(main + 'Info.plist', b''), (main + 'Demo', b'fixture only')],
    'integrityMismatch': [(main + 'Info.plist', marker)],
    'preflightSpace': [(main + 'Info.plist', marker)],
}
for reason, members in fixtures.items():
    p = root / (reason + '.ipa')
    with zipfile.ZipFile(p, 'w', compression=zipfile.ZIP_STORED, allowZip64=True) as z:
        for name, data in members:
            z.writestr(name, data)
    content = p.read_bytes()
    assert b'PK\x06\x06' in content and b'PK\x06\x07' in content
    # Python emits optional ZIP64 information even when the classic EOCD
    # offset also fits. Set the standard sentinel to require the 64-bit offset.
    eocd = content.rindex(b'PK\x05\x06')
    content = content[:eocd + 16] + b'\xff' * 4 + content[eocd + 20:]
    p.write_bytes(content)
    if reason == 'integrityMismatch':
        assert content.count(marker) == 1
        p.write_bytes(content.replace(marker, b'X' + marker[1:]))
    p.chmod(0o444)
