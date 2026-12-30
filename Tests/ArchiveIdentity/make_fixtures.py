import hashlib, os, pathlib, sys, zipfile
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

if os.getenv('FEATHER_ID_LARGE')=='1':
    large=root/'large-original.ipa'
    with large.open('wb') as out:
        out.seek((1<<32)+8192)
        with zipfile.ZipFile(original) as src, zipfile.ZipFile(out,'w',allowZip64=True) as dest:
            for entry in src.infolist(): dest.writestr(entry,src.read(entry))
    assert large.stat().st_size>2**32
    (root/'expected-large.sha').write_text(sha(large))
    print('Optional complete-input SHA fixture:',large.stat().st_size,'logical bytes,',large.stat().st_blocks*512,'physically allocated bytes')
