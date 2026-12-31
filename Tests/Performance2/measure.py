#!/usr/bin/env python3
"""Two revision native-path benchmark. Independent full ZIP validation in each trial.
No signing, installation or user data. See PROTOCOL.md for the predeclared metrics."""
import argparse, datetime, hashlib, importlib.util, json, math, os, pathlib, platform, shutil, statistics, subprocess, sys, tempfile
P=pathlib.Path
HERE=P(__file__).resolve().parent
HARNESS=HERE.parent/'Snapshots'/'bench_pinned.py'
spec=importlib.util.spec_from_file_location('fixture',HARNESS);h=importlib.util.module_from_spec(spec);spec.loader.exec_module(h)
def git(root,*args):
    return subprocess.check_output(['git','-C',root,*args],text=True).strip()
def build(root,dep,output,workers):
    io=root/'Feather/Utilities/ArchiveIO'; snap=root/'Feather/Backend/Snapshots'
    cc=[os.environ.get('CC','cc'),'-std=gnu11','-O2','-D_FORTIFY_SOURCE=3']
    objs=[]
    for name in ['ioapi','zip','unzip']:
        obj=output.parent/(output.name+'-'+name+'.o');subprocess.run([*cc,'-I',dep/'include','-c',dep/(name+'.c'),'-o',obj],check=True);objs.append(obj)
    if 'FARWriteSnapshotIPAWithWorkers(' in (io/'FARStreamWriter.h').read_text():
        cc+=['-DTEST_CANDIDATE_WORKER_API',f'-DFEATHER_BENCH_WORKERS={workers}']
    if 'FARWriteSnapshotIPAWithLease(' in (io/'FARStreamWriter.h').read_text():cc+=['-DTEST_CANDIDATE_LIVE_LEASE']
    cmd=[*cc,'-Wall','-Wextra','-Werror','-I',io,'-I',snap,HERE/'driver.c',snap/'FeatherSnapshot.c',io/'FeatherArchiveIO.c',io/'Identity/ArchiveIdentityNative.c',io/'Stream/FARDirectCapture.c',io/'FARStreamWriter.c',*objs,'-pthread','-lz']
    if platform.system()!='Darwin':cmd+=['-lcrypto']
    subprocess.run([*cmd,'-o',output],check=True)
def main():
    p=argparse.ArgumentParser()
    for name in ('baseline','candidate','minizip','work','out'):p.add_argument('--'+name,type=P,required=True)
    p.add_argument('--pairs',type=int,default=8,choices=range(1,17));p.add_argument('--groups',type=int,default=16,choices=range(1,33));p.add_argument('--workers',type=int,default=4,choices=range(1,7));a=p.parse_args()
    paths={key:getattr(a,key).resolve() for key in ('baseline','candidate','minizip','work','out')};dep=paths['minizip']
    if shutil.disk_usage(paths['work']).free<1600*1024**2:raise RuntimeError('1.6 GiB free required')
    for row in (HERE.parent/'ArchiveIO/minizip.sha256').read_text().splitlines():
        sha,name=row.split('  ',1);assert h.digest_file(dep/name)==sha
    snapshots={k:{'commit':git(paths[k],'rev-parse','HEAD'),'working_tree_dirty':bool(git(paths[k],'status','--porcelain','--untracked-files=no'))} for k in ('baseline','candidate')}
    if any(arm['working_tree_dirty'] for arm in snapshots.values()):raise RuntimeError('must benchmark clean revisions')
    with tempfile.TemporaryDirectory(dir=paths['work']) as d:
        wd=P(d);ipa=wd/'source.ipa';files,dirs=h.make_fixture(ipa,a.groups);digest=h.digest_file(ipa)
        runners={k:wd/k for k in ('baseline','candidate')}
        for k,r in runners.items():
            build(paths[k],dep,r,a.workers)
            assert git(paths[k],'rev-parse','HEAD')==snapshots[k]['commit']
            assert not git(paths[k],'status','--porcelain','--untracked-files=no')
            snapshots[k]['binary_sha256']=h.digest_file(r)
        trials=[];info=files['Payload/Bench.app/Info.plist']['sha256']
        for pair in range(a.pairs):
            for k in (('baseline','candidate') if pair%2==0 else ('candidate','baseline')):
                print(f'pair={pair+1}/{a.pairs} arm={k}',file=sys.stderr,flush=True)
                result=h.one(runners[k],wd/'working',ipa,digest,info,'direct',files,dirs)
                trials.append({'pair':pair+1,'arm':k,'metrics':result['summary'],'native_import':result['cold_import_phases'],'native_post':result['post_import_phases'],'verified':result['independent_zip_verify'],'cas_objects':result['unique_canonical_objects']})
        s={};times={}
        for k in runners:
            series=[r['metrics'] for r in trials if r['arm']==k]
            s[k]={'median':{n:statistics.median(r[n] for r in series) for n in series[0]},'p95_nearest_rank_verified_wall_s':sorted(r['verified_pipeline_wall_s'] for r in series)[math.ceil(.95*len(series))-1]}
            times[k]=s[k]['median']['verified_pipeline_wall_s']
        result={'schema':1,'timestamp_utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),'host':platform.platform(),'online_cpu':os.cpu_count(),'minizip':'2.1.2 source SHA verified','arms':snapshots,'groups':a.groups,'pairs':a.pairs,'workers_limit':a.workers,'logical_bytes':sum(v['size'] for v in files.values()),'source_zip_bytes':ipa.stat().st_size,'source_sha256':digest,'driver_sha256':h.digest_file(HERE/'driver.c'),'same_harness_sha256':h.digest_file(HARNESS),'metrics':s,'verified_throughput_ratio':times['baseline']/times['candidate'],'verified_time_reduction':1-times['candidate']/times['baseline'],'trials':trials}
        paths['out'].write_text(json.dumps(result,indent=1)+'\n')
        print(json.dumps({k:result[k] for k in ('pairs','logical_bytes','verified_throughput_ratio','verified_time_reduction')},sort_keys=True))
if __name__=='__main__':main()
