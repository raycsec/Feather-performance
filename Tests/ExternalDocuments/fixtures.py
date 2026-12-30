from pathlib import Path
import plistlib,sys,zipfile,datetime
root=Path(sys.argv[1])
info=plistlib.dumps(dict(CFBundleExecutable='Demo',CFBundleIdentifier='org.example.local',CFBundlePackageType='APPL'))
def make(name,entries,offset=0):
    with (root/name).open('xb') as f:
        if offset:f.seek(offset)
        with zipfile.ZipFile(f,'w',allowZip64=True) as z:
            for k,v in entries:z.writestr(k,v)
app=[('Payload/Demo.app/Info.plist',info),('Payload/Demo.app/Demo',b'our harmless fixture; not executable')]
for n in ['no-extension','actual.IPA','picture.jpg']:make(n,app)
make('large-offset',app,2**32+4096)
make('plain.ipa',[('Readme',b'plain ZIP')]);make('empty.zip',[])
make('ambiguous',app+[('Payload/Other.app/Info.plist',info)])
make('no-exe',[app[0]])
make('broken-info',[('Payload/Demo.app/Info.plist',b'not a plist'),app[1]])
make('bad-crc',app); b=(root/'bad-crc').read_bytes(); p=b.index(b'org.example.local');(root/'bad-crc').write_bytes(b[:p]+b'Z'+b[p+1:])
(root/'truncated.ipa').write_bytes((root/'actual.IPA').read_bytes()[:-11])
(root/'wrong.ipa').write_bytes(b'unrelated ordinary data')
(root/'private.ipa').write_bytes(b'-----BEGIN PRIVATE KEY-----\nnot a real key\n')
(root/'binary.plist').write_bytes(plistlib.dumps({'a':'b'},fmt=plistlib.FMT_BINARY))
(root/'profile.plist').write_bytes(plistlib.dumps(dict(UUID='11111111-2222-4333-8444-555555555555',ExpirationDate=datetime.datetime(2030,1,1),Entitlements={},DeveloperCertificates=[])))
(root/'ordinary.xml').write_bytes(b'<?xml version="1.0"?><svg></svg>')
with (root/'ambiguous-prefix').open('wb') as f:
    f.write(b'not a ZIP prefix')
    with zipfile.ZipFile(f,'w') as z:
        for k,v in app:z.writestr(k,v)
(root/'broken.plist').write_bytes(b'bplist00INVALID')
(root/'link.ipa').symlink_to(root/'actual.IPA')

(root/"picture.jpg").chmod(0o444)
