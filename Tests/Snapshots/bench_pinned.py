"""Measure real first import of the SAME generated IPA. Run on a private ext4 work-parent.
No actual device install, Foundation/Core Data UI, signing identity or third-party IPA.
One new native process per operation; OS page cache deliberately not flushed."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import random
import resource
import shutil
import stat
import statistics
import struct
import subprocess as sp
import tempfile
import time
import uuid
import zipfile
import zlib

REPO=Path(__file__).resolve().parents[2]
MIB=1024**2
WHEN=(2024,3,4,5,6,8)
def digest(b):return hashlib.sha256(b).hexdigest()
def digest_file(p):
    h=hashlib.sha256()
    with p.open('rb') as f:
        while b:=f.read(256*1024):h.update(b)
    return h.hexdigest()
def real_png(seed):
    rng=random.Random(seed);rows=b''.join(b'\0'+rng.randbytes(512*3) for _ in range(512))
    def chunk(k,b):return struct.pack('>I',len(b))+k+b+struct.pack('>I',zlib.crc32(k+b))
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',512,512,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(rows))+chunk(b'IEND',b'')
def make_fixture(ipa,groups):
    files={};dirs={'Payload/','Payload/Bench.app/'}
    with zipfile.ZipFile(ipa,'w',allowZip64=True,compresslevel=1) as z:
        def add(rel,data,mode=0o644,store=False):
            n='Payload/Bench.app/'+rel
            zi=zipfile.ZipInfo(n,WHEN);zi.create_system=3;zi.external_attr=(stat.S_IFREG|mode)<<16
            zi.compress_type=zipfile.ZIP_STORED if store else zipfile.ZIP_DEFLATED
            z.writestr(zi,data,compress_type=zi.compress_type,compresslevel=1)
            files[n]={'size':len(data),'sha256':digest(data),'mode':mode}
            p=Path(n).parent
            while str(p)!='.':dirs.add(str(p)+'/');p=p.parent
        # Deliberately shuffled archive order, nested resources and implicit directories.
        for i in range(groups):
            key=7723+i
            random_bytes=random.Random(key).randbytes(2*MIB)
            add(f'Assets/R{i}/opaque.dat',random_bytes,store=True)
            add(f'OtherBundle.bundle/Reuse{i}/renamed',random_bytes,store=True)
            line=(f'{{"source":"synthetic-{i:04d}","asset":"Repeated text from a private fixture","version":1}}\n').encode()
            add(f'Metadata/Set{i}/rows.txt',(line*((2*MIB)//len(line)+1))[:2*MIB])
            table=bytes(65+x%16 for x in range(256));add(f'Assets/R{i}/labels.bin',random.Random(2341+i).randbytes(2*MIB).translate(table))
        for i in range(4):add(f'Images/really-image-{i}.opaque',real_png(10000+i),store=True)
        # Executable mode is realistic. Its content is authored plain fixture data, NOT signed/installable code.
        add('Demo',b'own import fixture; not an installable application\n',0o755)
        add('Info.plist',plistlib.dumps({'CFBundleIdentifier':'org.example.pinned-benchmark','CFBundleExecutable':'Demo',
            'CFBundleName':'Bench','CFBundleVersion':'1','CFBundlePackageType':'APPL'}))
    return files,dirs

def build(dep,where):
    for line in (REPO/'Tests/ArchiveIO/minizip.sha256').read_text().splitlines():
        expected,name=line.split('  ',1)
        assert digest_file(dep/name)==expected,name
    src=REPO/'Feather/Utilities/ArchiveIO';core=REPO/'Feather/Backend/Snapshots'
    cc=[os.getenv('CC','cc'),'-std=gnu11','-O2','-D_FORTIFY_SOURCE=3']
    objs=[]
    for unit in ('ioapi','zip','unzip'):
        p=where/(unit+'.o');sp.run(cc+['-I',dep/'include','-c',dep/(unit+'.c'),'-o',p],check=True);objs.append(p)
    end=[] if platform.system()=='Darwin' else ['-lcrypto']
    out=where/'run'
    sp.run(cc+['-Wall','-Wextra','-Werror','-I',src,'-I',core,Path(__file__).with_name('bench_pinned.c'),
        core/'FeatherSnapshot.c',src/'FeatherArchiveIO.c',src/'Identity/ArchiveIdentityNative.c',src/'FARStreamWriter.c',
        src/'Stream/FARDirectCapture.c',*objs,'-pthread','-lz',*end,'-o',out],check=True)
    return out

def footprint(root):
    """Owned tree only. Count each allocated inode once; refs are hardlinks."""
    seen=set();total=0;app=False
    def walk(p):
        nonlocal total,app
        try:
            st=p.lstat()
            key=(st.st_dev,st.st_ino)
            if key in seen:return
            seen.add(key);total+=st.st_blocks*512
            if not stat.S_ISDIR(st.st_mode):return
            app|=p.name.endswith('.app')
            for item in p.iterdir():walk(item)
        except (FileNotFoundError,NotADirectoryError):pass
    walk(root);return total,app
def native(runner,args,work):
    p=sp.Popen([runner,*args],stdout=sp.PIPE,stderr=sp.PIPE,text=True)
    peak=0;ever_app=False;samples=0
    while p.poll() is None:
        used,found=footprint(work);peak=max(peak,used);ever_app|=found;samples+=1;time.sleep(.02)
    out,err=p.communicate()
    if p.returncode:raise RuntimeError((args,p.returncode,out,err))
    used,found=footprint(work);return [json.loads(line) for line in out.splitlines()],max(used,peak),ever_app or found,samples+1
def indexed(rows):return {r['phase']:r for r in rows if 'phase' in r}
def verify(dest,files,dirs):
    wall=time.perf_counter();cpu=time.process_time()
    with zipfile.ZipFile(dest) as z:
        allfiles=z.infolist();names=[m.filename for m in allfiles]
        assert len(names)==len(set(names))
        produced_dirs={i.filename for i in allfiles if i.is_dir()}
        # Payload/ virtual parent may be implicit in an export; every actual tree directory must match.
        assert produced_dirs-{'Payload/'}==dirs-{'Payload/'},produced_dirs.symmetric_difference(dirs)
        records={m.filename:m for m in allfiles if not m.is_dir()};assert set(records)==files.keys()
        times=sum(m.date_time==WHEN for m in records.values())
        for path,m in records.items():
            h=hashlib.sha256();n=0
            with z.open(m) as f:
                while chunk:=f.read(256*1024):h.update(chunk);n+=len(chunk)
            assert (n,h.hexdigest(),m.external_attr>>16&0o777)==(files[path]['size'],files[path]['sha256'],files[path]['mode']),path
    return {'wall_s':time.perf_counter()-wall,'cpu_s':time.process_time()-cpu,'regular_members':len(records),'tree_directories':len(dirs)-1,
            'regular_members_matching_source_DOS_mtime':times,'verified_logical_bytes':sum(f['size'] for f in files.values())}
def one(runner,where,ipa,source_sha,info_sha,mode,files,dirs):
    start=time.perf_counter();start_parent=time.process_time();ch0=resource.getrusage(resource.RUSAGE_CHILDREN)
    where.mkdir();v=str(uuid.uuid4())
    imported,import_peak,app_seen,ns=native(runner,[mode,ipa,where,v,'-',source_sha],where)
    phases=indexed(imported);snap=imported[-1]
    assert snap['logical_bytes']==sum(f['size'] for f in files.values())
    assert snap['archive_sha256']==source_sha
    if (mode=='legacy')!=app_seen:raise AssertionError((mode,'unexpected source tree observation',app_seen))
    stage=where/'extraction';tree_size=footprint(stage)[0] if stage.exists() else 0
    cas=where/'cas';object_count=sum(p.is_file() for p in (cas/'objects').glob('*/*'))
    at_commit=footprint(cas)[0]
    wall=time.perf_counter();cpu=time.process_time()
    if stage.exists():shutil.rmtree(stage)
    cleanup={'wall_s':time.perf_counter()-wall,'cpu_s':time.process_time()-cpu}
    exported,export_peak,another_app,ne=native(runner,['export',ipa,where,v,snap['snapshot'],info_sha],where)
    assert not another_app
    e=indexed(exported);dest=where/'exported.ipa';checked=verify(dest,files,dirs)
    if mode=='direct':assert checked['regular_members_matching_source_DOS_mtime']==len(files)
    end=time.perf_counter();ch1=resource.getrusage(resource.RUSAGE_CHILDREN)
    total_cpu=time.process_time()-start_parent+(ch1.ru_utime+ch1.ru_stime)-(ch0.ru_utime+ch0.ru_stime)
    summary={'verified_pipeline_wall_s':end-start,'verified_pipeline_cpu_s_including_sampler':total_cpu,
        'pipeline_working_peak_sampled':max(import_peak,export_peak),
        'pipeline_peak_plus_input':max(import_peak,export_peak)+ipa.stat().st_blocks*512,
        'export_native_maxrss_kib':max(x['native_maxrss_kib'] for x in e.values()),'cold_import_wall_s':sum(x['wall_s'] for x in phases.values())+cleanup['wall_s'],
        'cold_import_cpu_s':sum(x['cpu_s'] for x in phases.values())+cleanup['cpu_s'],
        'cold_import_native_maxrss_kib':max(x['native_maxrss_kib'] for x in phases.values()),
        'cold_import_read_chars':sum(x['process_read_chars'] for x in phases.values()),
        'cold_import_write_chars':sum(x['process_write_chars'] for x in phases.values()),
        'cold_import_working_peak_sampled':import_peak,'cold_import_peak_plus_input':import_peak+ipa.stat().st_blocks*512,
        'extracted_tree_allocated_at_commit':tree_size,'cas_allocated_at_commit':at_commit,
        'export_wall_s':e['snapshot_to_temporary_ipa']['wall_s'],'export_cpu_s':e['snapshot_to_temporary_ipa']['cpu_s'],
        'exported_ipa_bytes':dest.stat().st_size,'exported_ipa_allocated':dest.stat().st_blocks*512,
        'export_peak_including_cas_index_ipa':export_peak,'independent_verify_wall_s':checked['wall_s']}
    result={'summary':summary,'cold_import_phases':phases,'delete_legacy_stage':cleanup,'snapshot':snap,
            'unique_canonical_objects':object_count,'cold_import_full_tree_seen':app_seen,'sample_observations':{'import':ns,'export':ne},
            'post_import_phases':e,'independent_zip_verify':checked}
    shutil.rmtree(where);return result

def main():
    ap=argparse.ArgumentParser();ap.add_argument('--minizip',type=Path,required=True)
    ap.add_argument('--work-parent',type=Path,required=True);ap.add_argument('--groups',type=int,default=16)
    ap.add_argument('--trials',type=int,default=3);args=ap.parse_args()
    if not 1<=args.groups<=32 or not 1<=args.trials<=10:ap.error('groups 1..32, trials 1..10')
    if shutil.disk_usage(args.work_parent).free<1500*MIB:ap.error('requires 1500 MiB free for bounded test work')
    with tempfile.TemporaryDirectory(dir=args.work_parent,prefix='feather-A-B-') as tmp:
        t=Path(tmp).resolve();runner=build(args.minizip.resolve(),t)
        core=REPO/'Feather/Backend/Snapshots';arc=REPO/'Feather/Utilities/ArchiveIO'
        components=sorted({*core.glob('*.h'),core/'FeatherSnapshot.c',arc/'FeatherArchiveIO.c',arc/'FeatherArchiveIO.h',
            arc/'FARStreamWriter.c',*arc.glob('Stream/*.[ch]'),*arc.glob('Identity/*.[ch]'),Path(__file__).with_name('bench_pinned.c').resolve()})
        source_hashes={str(f.relative_to(REPO)):digest_file(f) for f in components}
        ipa=t/'authored.ipa';files,dirs=make_fixture(ipa,args.groups);source=digest_file(ipa)
        info=files['Payload/Bench.app/Info.plist']['sha256'];rows={'legacy':[],'direct':[]}
        for n in range(args.trials):
            for mode in (('legacy','direct') if not n%2 else ('direct','legacy')):
                rows[mode].append(one(runner,t/f'job-{n}-{mode}',ipa,source,info,mode,files,dirs))
        print(json.dumps({'schema':1,'platform':platform.platform(),'filesystem':sp.check_output(['df','-PT',str(t)],text=True).splitlines()[-1].split()[1] if platform.system()=='Linux' else 'unmeasured',
            'fixture':'authored, non-sparse mixed real IPA; random binary, renamed duplicate file bytes, repeated JSON text, semi-compressible labels and 4 valid PNGs, not an installable signed app',
            'native_input_source_sha256':source_hashes,'python_version':platform.python_version(),'zlib_runtime':zlib.ZLIB_RUNTIME_VERSION,
            'minizip':'Zip 2.1.2; native source hashes verified against Tests/ArchiveIO/minizip.sha256',
            'source_sha256':source,'source_ipa_bytes':ipa.stat().st_size,'source_ipa_allocated':ipa.stat().st_blocks*512,
            'source_logical_regular_bytes':sum(v['size'] for v in files.values()),'regular_files':len(files),
            'settings':{'cold_definition':'new process and empty CAS; OS page cache NOT reset',
                'fingerprint_chunk':65536,'decode_chunk':65536,'legacy_max_inflate_workers':2,'direct_workers':1,
                'direct_index_budget':8*MIB,'cas_policy':'balanced','zip_policy':'adaptive -2','free_reserve':32*MIB,
                'working_disk_metric':'per-interval st_blocks*512 over owned working tree, unique inodes including directories; no kernel journals/unlinked tmp files; source IPA separate',
                'nominal_sample_delay_seconds':.02,'end_to_end':'native fingerprint, full import, release legacy extraction, bounded verified Info.plist lookup, direct snapshot export, independent per-member CRC/SHA/mode/size verification. Includes process launches and sampler time; excludes input generation and final deletion of benchmark CAS/verified IPA','IO_metric':'Linux process rchar/wchar, not physical device throughput. Native RSS includes C runtime; Python sampler and fixture generation excluded.'},
            'trials_per_mode':args.trials,'medians':{m:{k:statistics.median(r['summary'][k] for r in rr) for k in rr[0]['summary']} for m,rr in rows.items()},
            'runs':rows},indent=2))
if __name__=='__main__':main()
