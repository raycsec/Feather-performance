"""Optional pipeline experiment. Mixed compressible/incompressible public-free synthetic data only."""
import hashlib,json,os,pathlib,random,shutil,statistics,subprocess,sys,uuid,zipfile
exe,work=map(pathlib.Path,sys.argv[1:]);src=work/'mixed-pipeline.ipa'
rng=random.Random(1975); logical=0
with zipfile.ZipFile(src,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=5) as z:
    meta=b'synthetic app info';z.writestr('Payload/Bench.app/Info.plist',meta);logical+=len(meta)
    for i in range(max(48,min(384,int(os.getenv("FEATHER_PIPE_MEMBERS","96"))))):
        if i%3==0: data=rng.randbytes(1<<20)
        elif i%3==1: data=rng.randbytes(8192)*128
        else: data=(b'ab4d10e'+i.to_bytes(2,'little'))*((1<<20)//9)
        logical+=len(data);z.writestr(f'Payload/Bench.app/group{i%6}/r{i:03d}',data)
series={0:[],1:[]}
order=(1,0,0,1,1,0,0,1) if os.getenv('FEATHER_PIPE_REVERSE')=='1' else (0,1,1,0,0,1,1,0)
for ix,route in enumerate(order):
    st=work/f'ab{ix}';id=str(uuid.uuid4())
    r=subprocess.run([exe,str(route),src,st,id],capture_output=True,text=True,check=True,timeout=180)
    sample=json.loads(r.stdout);assert sample['error']==sample['validation']==0 and sample['bytes']==logical
    series[route].append(sample);shutil.rmtree(st)
# Consumer cancellation while producer's second slot is busy; immutable
# publication must remain absent (native runner checks FS_EXISTS).
st=work/'abort-pipeline'
r=json.loads(subprocess.run([exe,'1',src,st,str(uuid.uuid4())],env={**os.environ,'FAR_PIPE_CANCEL':'262144'},
                            capture_output=True,text=True,timeout=30,check=True).stdout)
assert r['error']!=0
def median(group,k):return statistics.median(s[k] for s in series[group])
print(json.dumps({'fixture':'test-only-2-slot-CAS-pipeline','bytes':logical,'order':order,'zip_bytes':src.stat().st_size,'runs':series,
                  'serial_median_seconds':median(0,'seconds'),'pipeline_median_seconds':median(1,'seconds'),
                  'wall_ratio':median(0,'seconds')/median(1,'seconds'),'serial_median_cpu':median(0,'cpu_seconds'),
                  'pipeline_median_cpu':median(1,'cpu_seconds'),'queue_capacity_bytes':series[1][0]['queue_struct_bytes'],
                  'cancellation_no_published_version':True},sort_keys=True))
