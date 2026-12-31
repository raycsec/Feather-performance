"""Linux diagnostic profile with balanced six orders. Original fixture only.
Use three source roots: shipped P2, P4 just before canonical Unicode keys,
and the frozen P4 candidate. All wrap calls forward unchanged to product code.
Fresh process and fresh empty CAS on every measurement. Comparing an older
snapshot for diagnosis is NOT proposing to weaken the new candidate."""
import sys,os,re,subprocess as sp,tempfile,itertools,statistics,json,uuid
from pathlib import Path
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parents[1]/"Performance2"));import measure as m
names=["fs_snapshot_import_sink","FARPrepareStream","FARReplayStreamWithResume","fs_snapshot_import_commit","SHA256_Update","unzReadCurrentFile","inflate","crc32","compress2","fsync","read","pread","write"]
def build(root,dep,wd,label):
    io=root/"Feather/Utilities/ArchiveIO";snap=root/"Feather/Backend/Snapshots"
    base=["cc","-O2","-std=gnu11","-D_FORTIFY_SOURCE=3"]
    objs=[wd/(n+".o") for n in ["ioapi","zip","unzip"]]
    for o in objs:
        if not o.exists():sp.run([*base,"-I",dep/"include","-c",dep/(o.stem+".c"),"-o",o],check=True)
    runner=wd/label
    sp.run([*base,"-DTEST_CANDIDATE_WORKER_API","-DFEATHER_BENCH_WORKERS=4","-DTEST_CANDIDATE_LIVE_LEASE",
           "-I",io,"-I",snap,HERE/"profile.c",HERE.parents[1]/"Performance2/driver.c",
           snap/"FeatherSnapshot.c",io/"FeatherArchiveIO.c",io/"Identity/ArchiveIdentityNative.c",io/"Stream/FARDirectCapture.c",
           io/"FARStreamWriter.c",*objs,*["-Wl,--wrap="+n for n in names],"-pthread","-lz","-lcrypto","-o",runner],check=True)
    return runner
def main():
    if len(sys.argv)!=7:sys.exit("probe.py P2 PRE_UNICODE P4 MINIZIP WORK OUT.json")
    labels=os.environ.get("FEATHER_PROFILE_LABELS","p2,pre_unicode,p4").split(",");assert len(set(labels))==len(labels)==3 and all(re.fullmatch(r"[a-z][a-z0-9_]{0,30}",label) for label in labels)
    roots=dict(zip(labels,[Path(x).resolve() for x in sys.argv[1:4]]));dep,w,out=map(lambda x:Path(x).resolve(),sys.argv[4:])
    commits={label:m.git(root,"rev-parse","HEAD") for label,root in roots.items()}
    assert all(not m.git(root,"status","--porcelain","-uno") for root in roots.values())
    for line in (m.HERE.parent/"ArchiveIO/minizip.sha256").read_text().splitlines():
        sha,name=line.split("  ",1);assert m.h.digest_file(dep/name)==sha
    with tempfile.TemporaryDirectory(dir=w) as tmp:
        wd=Path(tmp);source=wd/"input.ipa";files,_=m.h.make_fixture(source,16);s=m.h.digest_file(source)
        assert s=="e1887778b4012538ab8fbbdb2713957d6a1f7e7524d1a6176ff8e4eeb6c6e776"
        targets={label:build(root,dep,wd,label) for label,root in roots.items()}
        rows=[];orders=list(itertools.permutations(roots))
        for group,order in enumerate(orders):
            for arm in order:
                with tempfile.TemporaryDirectory(dir=wd) as temp:
                    z=sp.run([targets[arm],"direct",source,temp,str(uuid.uuid4()),"-",s],capture_output=True,text=True,check=True)
                    record=list(map(json.loads,z.stdout.splitlines()));assert record[-1]["logical_bytes"]==sum(x["size"] for x in files.values()) and record[-1]["archive_sha256"]==s
                    rows.append({"order":group+1,"arm":arm,"profile":json.loads(z.stderr),"import":record[:-1]})
        summaries={a:{k:statistics.median(row["profile"][k]["ns"] for row in rows if row["arm"]==a)/1e6 for k in rows[0]["profile"]} for a in roots}
        assert all(m.git(root,"rev-parse","HEAD")==commits[label] and not m.git(root,"status","--porcelain","-uno") for label,root in roots.items())
        out.write_text(json.dumps({"binary_sha256":{k:m.h.digest_file(v) for k,v in targets.items()},"linux_only":True,"source_sha":s,"input_bytes":source.stat().st_size,"commits":{label:m.git(root,"rev-parse","HEAD") for label,root in roots.items()},"order":orders,"median_milliseconds":summaries,"trials":rows},indent=1)+"\n")
        print(json.dumps(summaries,indent=1))
if __name__=="__main__":main()
