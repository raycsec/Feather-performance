import hashlib, pathlib, struct, sys, zipfile
root=pathlib.Path(sys.argv[1]); original=root/'original.ipa'; different=root/'different.ipa'
for path, sentinel in ((original,b'X'),(different,b'Y')):
    with zipfile.ZipFile(path,'w',zipfile.ZIP_STORED,allowZip64=True) as z:
        def add(name,data):
            info=zipfile.ZipInfo('Payload/Fixture.app/'+name,date_time=(2020,1,1,0,0,0))
            info.create_system=3;info.external_attr=0o100644<<16
            z.writestr(info,data)
        add('Info.plist',b'synthetic independent test, not a signed application')
        for i in range(4):
            add('asset-'+str(i),sentinel+bytes([i])*(4*1024**2-1))
assert original.stat().st_size==different.stat().st_size
def sha(f):
    h=hashlib.sha256()
    with f.open('rb') as stream:
        for b in iter(lambda:stream.read(256*1024),b''): h.update(b)
    return h.hexdigest()
(root/'expected.sha').write_text(sha(original))
