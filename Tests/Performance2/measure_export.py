"""Paired native CAS-to-IPA exports. Shared immutable, freshly built synthetic CAS.
Not an iOS app, signing/install, real device, or cold whole-pipeline benchmark.
"""
import argparse, datetime, hashlib, json, math, os, pathlib, platform, statistics
import subprocess, tempfile, uuid
from measure import build, git, h

P=pathlib.Path
def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for key in ('baseline','candidate','minizip','work','out'):
        parser.add_argument('--'+key,required=True,type=P)
    parser.add_argument('--pairs',type=int,choices=range(1,17),default=8)
    parser.add_argument('--groups',type=int,choices=range(1,33),default=16)
    parser.add_argument('--workers',type=int,choices=range(1,7),default=4)
    a=parser.parse_args();roots={k:getattr(a,k).resolve() for k in ('baseline','candidate')}
    snapshots={k:git(p,'rev-parse','HEAD') for k,p in roots.items()}
    for k,p in roots.items():
        if git(p,'status','--porcelain','--untracked-files=no'):raise ValueError(f'{k} checkout has uncommitted changes')
    dep=a.minizip.resolve()
    for row in (P(__file__).resolve().parents[1]/'ArchiveIO/minizip.sha256').read_text().splitlines():
        sha,path=row.split('  ',1)
        if h.digest_file(dep/path)!=sha:raise ValueError(f'MiniZip source hash mismatch: {path}')
    def native(runner,*args):
        return [json.loads(line) for line in subprocess.check_output([runner,*args],text=True).splitlines()]
    trials=[]
    with tempfile.TemporaryDirectory(dir=a.work.resolve()) as tmp:
        wd=P(tmp);ipa=wd/'input.ipa';files,dirs=h.make_fixture(ipa,a.groups)
        source=h.digest_file(ipa)
        info=files['Payload/Bench.app/Info.plist']['sha256']
        bins={k:wd/k for k in roots}
        for k,p in roots.items():build(p,dep,bins[k],a.workers)
        generation=str(uuid.uuid4());job=wd/'job';job.mkdir()
        seal=native(bins['baseline'],'direct',ipa,job,generation,'-',source)[-1]['snapshot']
        for pair in range(a.pairs):
            for k in (('baseline','candidate') if not pair%2 else ('candidate','baseline')):
                rows=native(bins[k],'export',ipa,job,generation,seal,info)
                row=h.indexed(rows)['snapshot_to_temporary_ipa']
                dest=job/'exported.ipa'
                verified=h.verify(dest,files,dirs)
                trials.append({'pair':pair+1,'arm':k,**row,'output_bytes':dest.stat().st_size,
                               'verified_bytes':verified['verified_logical_bytes']})
                dest.unlink()
        measures=('wall_s','cpu_s','native_maxrss_kib','output_bytes')
        stats={}
        for k in roots:
            rows=[r for r in trials if r['arm']==k]
            stats[k]={field:statistics.median(r[field] for r in rows) for field in measures}
            stats[k]['p95_wall_s']=sorted(r['wall_s'] for r in rows)[math.ceil(.95*len(rows))-1]
        result={'schema':1,'utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),
                'host':platform.platform(),'cpus_visible':os.cpu_count(),'workers_limit':a.workers,
                'pairs':a.pairs,'groups':a.groups,'revisions':snapshots,'binary_sha256':{k:h.digest_file(b) for k,b in bins.items()},
                'input_bytes':ipa.stat().st_size,'input_sha256':source,'logical_bytes':sum(f['size'] for f in files.values()),
                'regular_files':len(files),'medians':stats,'trials':trials}
        a.out.write_text(json.dumps(result,indent=1)+'\n')
        print(json.dumps(stats,indent=1))
if __name__=='__main__':main()
