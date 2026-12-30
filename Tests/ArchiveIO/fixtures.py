#!/usr/bin/env python3
"""Exercise the production C transfer, not an alternate extraction implementation."""
import hashlib, json, os, pathlib, plistlib, shutil, stat, struct, subprocess, sys, tempfile, time, warnings, zipfile
runner,work = map(pathlib.Path,sys.argv[1:])
def run(*args,expected=0,env=None):
    p=subprocess.run([str(runner),*map(str,args)],capture_output=True,text=True,env={**os.environ,**(env or {})})
    if not p.stdout.strip(): raise RuntimeError((p.returncode,p.stderr[:500]))
    result=json.loads(p.stdout)
    assert result['result']==expected and (p.returncode==0)==(expected==0),(args[0],result,p.stderr[:300])
    assert result['progress_valid']
    if expected==0: assert result['done']==result['total'] and result['done']>0
    return result
def within(name):
    p=work/name; p.mkdir(); return p
def digest(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda:f.read(1024**2),b''): h.update(chunk)
    return h.hexdigest()
def add(z,name,data,mode=0o100644,algo=zipfile.ZIP_DEFLATED):
    i=zipfile.ZipInfo(name);i.compress_type=algo;i.create_system=3;i.external_attr=mode<<16;z.writestr(i,data)
def fixture(name,items):
    f=work/(name+'.ipa')
    with zipfile.ZipFile(f,'w') as z:
        for e in items: add(z,*e)
    return f
info=plistlib.dumps({'CFBundleIdentifier':'test.feather.synthetic', 'CFBundleExecutable':'Test'})
root='Payload/Test.app/'
base=[(root+'Info.plist',info),(root+'Test',b'not an executable: local fixture',0o100755)]
def reject(name,extra,reason):
    f=fixture(name,base+extra)
    run('extract',f,within('out-'+name),expected=reason)
# End-to-end, including signed byte preservation (no signature trust assertion).
blob=b'abc123'*200000
f=fixture('source',base+[(root+'Resources/data',blob),(root+'ContentsAlias',b'Resources/data',0o120777),
                         (root+'empty/',b'',0o40755),(root+'_CodeSignature/CodeResources',b'fixture-only'),
                         ('SwiftSupport/outside.txt',b'outside the extracted app')])
before=digest(f); f.chmod(0o444)
w=within('extracted'); r=run('extract',f,w); assert digest(f)==before
app=w/'Payload/Test.app'; assert (app/'Resources/data').read_bytes()==blob
assert os.readlink(app/'ContentsAlias')=='Resources/data'
assert (app/'Test').stat().st_mode&0o777==0o755 and (app/'Info.plist').stat().st_mode&0o777==0o644
assert (app/'empty').is_dir() and not (w/'SwiftSupport').exists()
assert r['total']==len(blob)+len(info)+len(base[1][1])+len(b'Resources/data')+len(b'fixture-only')
# A compacted output contains the same signed bytes without touching the source directory.
for level in (0,1,9):
    g=work/f'roundtrip-{level}.ipa'
    r=run('write',str(app)+'/',g,level)
    with zipfile.ZipFile(g) as z:
        assert z.testzip() is None and z.read(root+'Resources/data')==blob and z.read(root+'Info.plist')==info
        assert z.getinfo(root+'Test').external_attr>>16 == (stat.S_IFREG|0o755)
        assert stat.S_ISLNK(z.getinfo(root+'ContentsAlias').external_attr>>16)
    w2=within('roundtrip-'+str(level)); run('extract',g,w2)
    assert (w2/root/'_CodeSignature/CodeResources').read_bytes()==b'fixture-only'
    assert os.readlink(w2/root/'ContentsAlias')=='Resources/data'
# Output contains only explicitly named app, no existing dst overwritten, no overwrite of trusted original.
old=work/'keep.ipa'; old.write_bytes(b'keep'); run('write',app,old,1,expected=6); assert old.read_bytes()==b'keep'
run('write',app,app/'nested.ipa',0,expected=2); assert not (app/'nested.ipa').exists()
run('write',app,work/'partial.ipa',1,env={'FEATHER_CANCEL_AFTER_BYTES':'1000'},expected=8)
assert not (work/'partial.ipa').exists() and not list(work.glob('.feather-ipa-*'))
run('extract',f,within('cancel'),env={'FEATHER_CANCEL_AFTER_BYTES':'100'},expected=8)
run('extract',f,within('budget'),env={'FEATHER_TEST_LIMIT_BYTES':'16'},expected=4)
run('extract',f,within('no-space'),env={'FEATHER_TEST_RESERVE_BYTES':str(2**64-1)},expected=5)
assert not list((work/'budget').iterdir()) and not list((work/'no-space').iterdir())
unrelated=within('nonempty'); (unrelated/'untouched').write_text('leave')
run('extract',f,unrelated,expected=6); assert (unrelated/'untouched').read_text()=='leave'
# Simple negative parser fixtures for the new code; never run third-party packages.
reject('ambiguous', [('Payload/Other.app/Info.plist',info)], 9)
reject('unsafe-name',[(root+'./unused',b'')],2)
reject('unsafe-link',[(root+'link',b'../unused',0o120777)],2)
reject('special',[(root+'device',b'',0o10644)],3)
with warnings.catch_warnings():
    warnings.simplefilter('ignore',UserWarning); reject('duplicate',[(root+'Info.plist',info)],6)
bad=fixture('bad-crc',[(root+'Info.plist',info,0o100644,zipfile.ZIP_STORED)])
data=bad.read_bytes(); pos=data.index(info); bad.write_bytes(data[:pos]+b'#'+data[pos+1:])
run('extract',bad,within('crc'),expected=7)
run('extract',fixture('missing',[(root+'data',b'abc')]),within('no-plist'),expected=9)
# Central-directory and local-header offset really exceeds 32 bits, while
# only a few KiB are physically allocated in the sparse file.
offset=work/'sparse-offset.ipa'
with offset.open('wb') as h:
    h.seek((1<<32)+12345)
    with zipfile.ZipFile(h,'w',allowZip64=True) as z:
        add(z,root+'Info.plist',info);add(z,root+'marker',b'zip64-offset-ok')
    size=h.tell()
assert size>2**32
w3=within('offset-output');run('extract',offset,w3)
assert (w3/root/'marker').read_bytes()==b'zip64-offset-ok'
print('PASS: native read/write, permissions, in-bundle link, byte preservation, no-clobber, read-only source, cancellation, real ZIP64 source offset and safety checks')
if os.getenv('FEATHER_LARGE_TEST')=='1':
    large=app/'large.dat'; logical=(1<<32)+65537
    with large.open('wb') as h:
        h.write(b'first!');h.seek(2**32-2);h.write(b'ABI64!');h.seek(logical-1);h.write(b'Z')
    largeHash=digest(large); zipped=work/'large.ipa'; out=within('large-output')
    t=time.monotonic();wr=run('write',app,zipped,1); writeSeconds=time.monotonic()-t
    with zipfile.ZipFile(zipped) as z:
        entry=z.getinfo(root+'large.dat');assert entry.file_size==logical
    t=time.monotonic();rd=run('extract',zipped,out);readSeconds=time.monotonic()-t
    same=out/root/'large.dat'; assert same.stat().st_size==logical and digest(same)==largeHash
    assert wr['total']>2**32 and rd['total']==wr['total'] and wr['peak_rss_kib']<131072 and rd['peak_rss_kib']<131072
    print(json.dumps({'fixture':'large_sparse_zip64_roundtrip','logical_file_bytes':logical,'zip_bytes':zipped.stat().st_size,'write_seconds':round(writeSeconds,3),'read_seconds':round(readSeconds,3),'write_rss_kib':wr['peak_rss_kib'],'read_rss_kib':rd['peak_rss_kib'],'physically_allocated_output_bytes':same.stat().st_blocks*512,'uncompressed_sha256':largeHash},sort_keys=True))
