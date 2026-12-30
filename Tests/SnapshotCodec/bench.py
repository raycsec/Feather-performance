"""Real CAS A/B with allocation, native timings + RSS, restored bytes, and no rewrite on policy change."""
import argparse
import hashlib
import json
from pathlib import Path
import random
import shutil
import statistics
import subprocess
import sys
import tempfile
from test_codec import HERE, ROOT, MAX, png, MAGIC

def content(kind,i):
    r=random.Random(11456+i)
    if kind=='obvious':
        pattern=(b'localized preview value %06d '*4)%(i,i,i,i)
        return (pattern*(MAX//len(pattern)+1))[:MAX]
    if kind=='png': return png(i)
    if kind in ('random','signing'): return r.randbytes(MAX)
    # Different generated plist-like records, not a single zero-filled block.
    words=['alpha','bravo','echo','home','settings','mode','preferences','files']
    parts=[('<key>fixture_%08x</key><string>%s %s</string>\n'%(r.getrandbits(32),r.choice(words),r.choice(words))).encode() for _ in range(1400)]
    return (b''.join(parts)*18)[:MAX]
def literal(i):
    r=random.Random(6330+i)
    # Generated repetitive per-version record bytes; not a real signature.
    terms=[b'\x30\x82'+r.randbytes(28)+b'FixtureSignerIdentity'*3 for _ in range(120)]
    unit=b''.join(terms)
    return (unit*30)[:180000]
def trial(exe,work,kind,count,repeats):
    a=work/'first'/'Fixture.app';b=work/'next'/'Fixture.app'
    a.mkdir(parents=True);b.mkdir(parents=True)
    expected={}
    for i in range(count):
        name='file%03d'%i;raw=content(kind,i)
        (a/name).write_bytes(raw)
        if kind=='signing':
            raw=raw[:MAX-180000]+literal(i)
        (b/name).write_bytes(raw);expected[name]=hashlib.sha256(raw).digest()
    rows=[]
    for enabled in [mode for rep in range(repeats) for mode in ([0,1,2][rep%3:]+[0,1,2][:rep%3])]:
        db=work/('cas%d'%enabled);out=work/('out%d'%enabled);out.mkdir()
        p=subprocess.check_output([exe,str(enabled),db,a,b,out])
        row=json.loads(p);row['policy']=enabled
        pool=list((db/'objects').glob('*/*'))
        row['objects']=len(pool)
        def head(p):
            with p.open('rb') as f: return f.read(8)
        row['envelopes']=sum(head(p)==MAGIC for p in pool)
        row['pool_st_size']=sum(p.stat().st_size for p in pool)
        row['pool_st_blocks_bytes']=sum(p.stat().st_blocks*512 for p in pool)
        assert row['new_disk']+row['changed_disk']==row['pool_st_size']
        assert row['hot_writes']==0
        # Alternate-policy hot capture would rewrite all old representations if
        # reuse were not immutable (even a no-new-bytes receipt is not proof).
        if not enabled: assert not row['envelopes']
        if enabled==2 and kind in ('text','signing','obvious'): assert row['envelopes']>0
        if enabled and kind=='obvious': assert row['envelopes']>0
        if kind in ('png','random'): assert not row['envelopes']
        assert {p.name:hashlib.sha256(p.read_bytes()).digest() for p in (out/'Fixture.app').iterdir()}==expected
        rows.append(row)
        shutil.rmtree(out);shutil.rmtree(db)
    assert len({(r['new_raw'],r['changed_raw']) for r in rows})==1
    result=[]
    for mode in (0,1,2):
        sample=[row for row in rows if row['policy']==mode]; current=sample[0].copy()
        for k in current:
            if k.endswith('_s'): current[k]=statistics.median(row[k] for row in sample)
            elif k=='maxrss_bytes': current[k]=max(row[k] for row in sample)
            else: assert all(row[k]==current[k] for row in sample)
        result.append(current)
    return result
def main():
    q=argparse.ArgumentParser();q.add_argument('--files',type=int,default=12);q.add_argument('--repeats',type=int,default=3);args=q.parse_args()
    if not 1<=args.files<=96: q.error('--files: 1..96')
    if not 1<=args.repeats<=9: q.error('--repeats: 1..9')
    with tempfile.TemporaryDirectory() as t:
        t=Path(t);s=ROOT/'Feather/Backend/Snapshots';exe=t/'ab'
        subprocess.run(['cc','-std=gnu11','-O2','-Wall','-Wextra','-Werror','-I',s,HERE/'ab.c',
                        s/'FeatherSnapshot.c','-lz',*([] if sys.platform=='darwin' else ['-lcrypto']),
                        '-o',exe],check=True)
        for kind in ['text','png','random','signing','obvious']:
            work=t/kind;work.mkdir()
            print(json.dumps({'fixture':kind,'files':args.files,'repeats':args.repeats,'runs':trial(exe,work,kind,args.files,args.repeats)}),flush=True)
            shutil.rmtree(work)
if __name__=='__main__': main()
