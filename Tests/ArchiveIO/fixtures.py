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
# Staged import (including an implicit Unicode directory and a legal legacy
# symlink), retaining original names. Independent alias proof precedes writes.
unicode_items=[(root+'合法/音声/e\u0301.txt',b'voice-test'),(root+'Café/資材.txt',b'scene'),(root+'link',b'Test',0o120777)]
uf=fixture('utf8-staged',base+unicode_items);ud=within('utf8-staged-tree');run('extract',uf,ud)
assert (ud/root/'合法/音声/e\u0301.txt').read_bytes()==b'voice-test' and (ud/root/'Café/資材.txt').read_bytes()==b'scene'
reject('folded-parent-in-staging',unicode_items+[(root+'CAFE\u0301/other',b'only-here')],2)
assert not list((work/'out-folded-parent-in-staging').iterdir())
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
run('extract',f,within('no-space'),env={'FEATHER_TEST_RESERVE_BYTES':str(2**64-1)},expected=13)
assert not list((work/'budget').iterdir()) and not list((work/'no-space').iterdir())
unrelated=within('nonempty'); (unrelated/'untouched').write_text('leave')
run('extract',f,unrelated,expected=6); assert (unrelated/'untouched').read_text()=='leave'
# Simple negative parser fixtures for the new code; never run third-party packages.
reject('ambiguous', [('Payload/Other.app/Info.plist',info)], 10)
reject('unsafe-name',[(root+'./unused',b'')],2)
reject('unsafe-link',[(root+'link',b'../unused',0o120777)],2)
reject('special',[(root+'device',b'',0o10644)],3)
with warnings.catch_warnings():
    warnings.simplefilter('ignore',UserWarning); reject('duplicate',[(root+'Info.plist',info)],2)
bad=fixture('bad-crc',[(root+'Info.plist',info,0o100644,zipfile.ZIP_STORED)])
data=bad.read_bytes(); pos=data.index(info); bad.write_bytes(data[:pos]+b'#'+data[pos+1:])
run('extract',bad,within('crc'),expected=7)
run('extract',fixture('missing',[(root+'data',b'abc')]),within('no-plist'),expected=11)
# Central-directory and local-header offset really exceeds 32 bits, while
# only a few KiB are physically allocated in the sparse file.
offset=work/'sparse-offset.ipa'
with offset.open('wb') as h:
    h.seek(((32<<30) if os.getenv('FEATHER_LARGE_TEST')=='1' else (1<<32))+12345)
    with zipfile.ZipFile(h,'w',allowZip64=True) as z:
        add(z,root+'Info.plist',info);add(z,root+'marker',b'zip64-offset-ok')
    size=h.tell()
assert size>2**32
print(f'Sparse source ZIP logical bytes: {size}; allocated bytes: {offset.stat().st_blocks*512}')
w3=within('offset-output');run('extract',offset,w3)
assert (w3/root/'marker').read_bytes()==b'zip64-offset-ok'
print('PASS: native read/write, permissions, in-bundle link, byte preservation, no-clobber, read-only source, cancellation, real ZIP64 source offset and safety checks')
if os.getenv('FEATHER_LARGE_TEST')=='1':
    from large_boundary import check as check_30_gib
    check_30_gib(work,run,info)
    # More than UINT16_MAX central-directory records (only Payload is written).
    countZip=work/'many-records.ipa'
    with zipfile.ZipFile(countZip,'w',allowZip64=True) as z:
        add(z,root+'Info.plist',info)
        for i in range(65536):
            add(z,f'metadata/{i:06d}',b'',algo=zipfile.ZIP_STORED)
    counted=within('many-records'); run('extract',countZip,counted)
    assert (counted/root/'Info.plist').read_bytes()==info and not (counted/'metadata').exists()
    print('PASS: 65,537 real central-directory records, only Payload materialized')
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
    print(json.dumps({'fixture':'large_sparse_zip64_roundtrip','logical_file_bytes':logical,'zip_bytes':zipped.stat().st_size,'write_seconds':round(writeSeconds,3),'read_seconds':round(readSeconds,3),'write_image_peak_kib':wr['image_peak_kib'],'read_image_peak_kib':rd['image_peak_kib'],'write_rss_kib':wr['peak_rss_kib'],'read_rss_kib':rd['peak_rss_kib'],'physically_allocated_output_bytes':same.stat().st_blocks*512,'uncompressed_sha256':largeHash},sort_keys=True))
# Two genuine independently inflated member streams with one publisher for
# logical progress. Each file hash is verified, not just total byte counts.
import random, statistics, platform
mixed = work/'mixed.ipa'
exp={}
rng = random.Random(1856)
n = max(18,min(512,int(os.getenv('FEATHER_BENCH_MEMBERS','72')))) if os.getenv('FEATHER_BENCHMARK')=='1' else 18
with zipfile.ZipFile(mixed,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=4) as z:
    z.writestr(root+'Info.plist',info)
    for i in range(n):
        # Incompressible entropy, tiled textures and strongly compressible
        # synthetic structured patterns. No real third-party game material.
        if i%3==0: data=rng.randbytes(1<<20)
        elif i%3==1: data=rng.randbytes(1<<14)*64
        else: data=(b'Feather portable benchmark '+i.to_bytes(2,'little'))*((1<<20)//29)
        key=root+f'group{i%4}/asset-{i:03d}.bin'
        z.writestr(key,data);exp[key]=hashlib.sha256(data).hexdigest()
samples={1:[],2:[]}
widths=(1,2,2,1,1,2,2,1) if os.getenv('FEATHER_BENCHMARK')=='1' else (1,2)
for k,width in enumerate(widths):
    dest=within(f'mix-run-{k}')
    start=time.monotonic()
    record=run('extract',mixed,dest,env={'FEATHER_TEST_WORKERS':str(width)})
    elapsed=time.monotonic()-start
    assert record['workers']==width and record['lane0_bytes']>0
    assert (record['lane1_bytes']>0)==(width==2) and record['lane0_bytes']+record['lane1_bytes']==record['done']
    for name,h in exp.items(): assert digest(dest/name)==h
    samples[width].append({'wall_seconds':round(elapsed,6),'cpu_seconds':record['cpu_seconds'],
                           'rss_kib':record['peak_rss_kib'],'image_peak_kib':record['image_peak_kib'],'lane_bytes':[record['lane0_bytes'],record['lane1_bytes']]})
    shutil.rmtree(dest)
assert run('extract',mixed,within('cancel-parallel'),env={'FEATHER_CANCEL_AFTER_BYTES':'2000000'},expected=8)['workers']==2
print(json.dumps({'fixture':'mixed-synthetic-members','member_count':n+1,'zip_bytes':mixed.stat().st_size,'logical_bytes':record['done'],
                  'platform':platform.system()+' '+platform.machine(),'serial':samples[1],'parallel':samples[2],
                  'median_wall_ratio_serial_over_parallel':round(statistics.median(s['wall_seconds'] for s in samples[1])/statistics.median(s['wall_seconds'] for s in samples[2]),3)},sort_keys=True))

# Four concurrent API callers in one process share the bounded native gate.
# Three finish with verified data; one cancels without poisoning the others.
if os.getenv('FEATHER_BENCHMARK')!='1':
    outputs=[within('multi-'+str(i)) for i in range(4)]
    p=subprocess.run([runner,'concurrent',mixed,*outputs],capture_output=True,text=True,timeout=90,check=True)
    assert json.loads(p.stdout)=={'complete':3,'cancelled':1}
    for i,d in enumerate(outputs):
        if i!=2:
            for name,h in exp.items(): assert digest(d/name)==h
    print('PASS: four same-process import callers, three complete and one cancelled')

# Actual pinned-fd native path: partial optional thread creation must never
# lose a claimed range or restart past an integrity error. 18 x ~1 MiB is
# enough independent work for up to five lanes under the 4 MiB/lane policy.
limited = work/'limited-runner'
for fail in (0,1):
    dest=within(f'fallback-{fail}')
    record=json.loads(subprocess.check_output([limited,'extract-pinned',mixed,dest],text=True,
        env={**os.environ,'FEATHER_FAIL_CREATE':str(fail),'FEATHER_TEST_WORKERS':'4'}))
    assert record['workers']==1+fail and record['progress_valid'] and record['done']==record['total']
    for name,h in exp.items(): assert digest(dest/name)==h
dest=within('live-pressure')
record=run('extract-pinned',mixed,dest,env={'FEATHER_TEST_WORKERS':'4','FEATHER_TEST_DROP_BUDGET':'1'})
assert record['ceiling_samples']>=2 and sum(record['worker_bytes'])==record['done']
# A worker already holding a range can finish exactly that range before retiring.
assert sum(record['worker_bytes'][1:]) <= (record['workers']-1)*(1<<20)
for name,h in exp.items(): assert digest(dest/name)==h
cancel=run('extract-pinned',mixed,within('four-cancel'),expected=8,
           env={'FEATHER_TEST_WORKERS':'4','FEATHER_CANCEL_AFTER_BYTES':'3000000'})
assert cancel['workers']==4 and 0<cancel['done']<cancel['total']

# A four-lane stored payload with one corrupted byte: CRC remains required;
# only disposable private staging is touched. Source never renamed/deleted.
bad=work/'four-crc.ipa'
with zipfile.ZipFile(bad,'w',compression=zipfile.ZIP_STORED) as z:
    z.writestr(root+'Info.plist',info)
    for i in range(8): z.writestr(root+str(i),bytes([i])* (3<<20))
with zipfile.ZipFile(bad) as z, bad.open('r+b') as f:
    item=z.getinfo(root+'4'); f.seek(item.header_offset)
    header=f.read(30);nameLen,extraLen=struct.unpack_from('<HH',header,26)
    f.seek(item.header_offset+30+nameLen+extraLen+500);f.write(b'x')
before=digest(bad)
assert run('extract-pinned',bad,within('four-crc'),expected=7,env={'FEATHER_TEST_WORKERS':'4'})['workers']==4
assert digest(bad)==before
print('PASS: pinned active pressure drop, fallback after 0/1 extra thread, four-lane cancellation and CRC refusal')

for after,expected in [(1,13),(3,5)]:  # lost while queued; lost during transfer
    dest=within(f'low-space-{after}')
    failed=subprocess.run([limited,'extract-pinned',mixed,dest],capture_output=True,text=True,
        env={**os.environ,'FEATHER_TEST_WORKERS':'4','FEATHER_FAIL_SPACE_AFTER':str(after),
             'FEATHER_TEST_RESERVE_BYTES':'1'})
    r=json.loads(failed.stdout);assert failed.returncode==1 and r['result']==expected
    if after==1: assert not list(dest.iterdir())
    else: assert r['workers']==4 and r['done']>0
print('PASS: reserve recheck after admission and active four-lane disk refusal')
