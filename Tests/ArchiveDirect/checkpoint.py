"""Two independent processes; a real kill leaves neither an installed app nor a published version."""
import hashlib,json,os,pathlib,random,signal,subprocess,sys,uuid,zipfile
native,root=map(pathlib.Path,sys.argv[1:]);V=lambda:str(uuid.uuid4())
A=root/'checkpoint-A.ipa'; B=root/'checkpoint-B.ipa'; info=b'<?xml version="1.0"?><plist version="1.0"><dict/></plist>'
M=1<<20; block=random.Random(0xF34).randbytes(M)
member=block*9; other=b'other fixture bytes'*80000
def make(path,tag):
 with zipfile.ZipFile(path,'w') as z:
  z.comment=tag
  for name,data in [('Info.plist',info),('A-large',member),('B-next',other)]:
   i=zipfile.ZipInfo('Payload/Test.app/'+name,(2025,1,2,3,4,6));i.external_attr=0o100644<<16
   i.compress_type=zipfile.ZIP_DEFLATED;z.writestr(i,data)
make(A,b'variant A');make(B,b'variant B')
assert A.stat().st_size==B.stat().st_size
size=len(member);total=size+len(other)+len(info)
def run(op,src,store,ver,opts=None,killed=False):
 cp=subprocess.run([native,op,src,store,ver],env={**os.environ,**(opts or {})},capture_output=True,text=True)
 if killed:
  assert cp.returncode==-signal.SIGKILL,(cp.returncode,cp.stdout,cp.stderr);return
 assert cp.returncode==0,(cp.returncode,cp.stdout,cp.stderr);return json.loads(cp.stdout)
def resume(store,src,with_hash=True):
 v=V();r=run('capture',src,store,v,{'FAR_HASH':str(int(with_hash))})
 assert r['r']==0 and r['commit']==1 and r['done']==r['total']==total,r
 verified=run('validate',src,store,v);assert verified['errno']==0 and verified['seal']==r['seal']
 dst=store.parent/(store.name+v);dst.mkdir()
 assert not run('restore',dst,store,v)['errno']
 restored=dst/'Test.app';assert (restored/'A-large').read_bytes()==member and (restored/'B-next').read_bytes()==other
 return r
def kill(store,after):
 v=V();run('capture',A,store,v,{'FAR_HASH':'1','FAR_KILL':str(after)},True)
 assert run('exists',A,store,v)['errno']!=0
def no_skip(r):assert r['resumed_members']==r['resumed_bytes']==0 and r['inflated']==total,r
# A known, checked-CRC boundary survives process termination, not a partial stream.
store=root/'crash-complete';kill(store,size+1)
assert (store/'.resume-v1/receipt').is_file()
r=resume(store,A);assert r['hashed']==A.stat().st_size and r['resumed_members']==1 and r['resumed_bytes']==size and r['inflated']==total-size,r
assert not (store/'.resume-v1').exists()
# Cancelling while the CAS is reading the previous boundary really stops
# between verified blocks (it must not jump straight to the member's end).
store=root/'cancel-resume';kill(store,size+1);v=V()
stopped=run('capture',A,store,v,{'FAR_HASH':'1','FAR_STOP':str(3*M)})
assert stopped['r']==8 and stopped['done']==3*M and not stopped['resumed_members'] and not stopped['inflated'],stopped
assert not (store/'.resume-v1').exists() and run('exists',A,store,v)['errno']!=0
# Explicit cancellation after a newly complete boundary recycles it too.
store=root/'cancel-capture';v=V()
stopped=run('capture',A,store,v,{'FAR_HASH':'1','FAR_STOP':str(size+1)})
assert stopped['r']==8 and not (store/'.resume-v1').exists() and not (store/'.stage').exists(),stopped
# Killing inside the first DEFLATE member has no usable boundary.
store=root/'crash-partial';kill(store,size-8192);assert not (store/'.resume-v1').exists();no_skip(resume(store,A))
# A deliberately damaged local cache block is not a usable boundary, even
# for the same original archive. Keep the input untouched; do not publish.
store=root/'crash-damaged';kill(store,size+1)
key=next(p for p in (store/'.resume-v1').iterdir() if len(p.name)==64)
key.chmod(0o600)
with key.open('r+b') as h:
 h.seek(-1,2);b=h.read(1);h.seek(-1,2);h.write(bytes([b[0]^1]))
key.chmod(0o400)
v=V();damaged=run('capture',A,store,v,{'FAR_HASH':'1'})
assert damaged['r']==7 and damaged['resumed_members']==0 and run('exists',A,store,v)['errno']!=0,damaged
# Changing even an irrelevant ZIP comment preserves size/entries/CRCs yet
# changes the complete original SHA. No reuse across these archives.
store=root/'crash-other';kill(store,size+1);no_skip(resume(store,B))
# New descriptor without the authenticated whole-source token cannot restore.
store=root/'crash-no-hash';kill(store,size+1);no_skip(resume(store,A,False))
print(json.dumps({'checkpoint':'actual SIGKILL, fresh process & UUID; immutable CAS restored/verified',
                  'archive_bytes_rehashed':r['hashed'],'inflated_on_retry':r['inflated'],
                  'resumed_member_bytes_verified_from_CAS':r['resumed_bytes'],'total_payload_bytes':total,
                  'cancel_during_resume_verified_bytes':3*M,'explicit_cancel_removes_checkpoint':True,'damaged_local_block_rejected':True,'partial_member_reinflated':True,'same_size_alternate_envelope_reinflated':True,
                  'no_whole_source_fingerprint_no_skip':True,'member_sha256':hashlib.sha256(member).hexdigest()}))
