import errno,hashlib,json,os,pathlib,plistlib,stat,struct,subprocess,sys,tempfile,uuid,warnings,zipfile
native,work=map(pathlib.Path,sys.argv[1:]);store=work/'store'
def create(name,items,base=0):
 f=work/(name+'.ipa')
 with f.open('wb') as h:
  if base:h.seek(base)
  with zipfile.ZipFile(h,'w',allowZip64=True) as z:
   for item in items:
    path,data,mode,*meta=item
    i=zipfile.ZipInfo(path,date_time=(2025,8,19,6,10,20));i.create_system=3;i.external_attr=mode<<16
    i.compress_type=zipfile.ZIP_DEFLATED if mode!=0o40755 else zipfile.ZIP_STORED
    if meta:i.extra=meta[0]
    z.writestr(i,data)
 return f
def run(cmd,path,id,env=None):
 x=subprocess.run([native,cmd,path,store,id],capture_output=True,text=True,env={**os.environ,**(env or {})},check=True)
 return json.loads(x.stdout)
def capture(path,expected=0,env=None,id=None):
 id=id or str(uuid.uuid4());r=run('capture',path,id,env)
 assert r['r']==expected,(path.name,expected,r)
 if expected==0:
  assert r['commit']==1 and r['done']==r['total']>0 and len(r['seal'])==64 and r['app']=='Test.app',r
  assert run('validate',path,id)['seal']==r['seal']
 else:
  assert r['abort']==0 and r['commit']==0 and run('exists',path,id)['errno']!=0
 return id,r
info=plistlib.dumps({'CFBundleIdentifier':'test.feather.direct','CFBundleExecutable':'Test','CFBundleVersion':'1'})
F=0o100644;X=0o100755;D=0o40755;L=0o120777
head='Payload/Test.app/'
# No root D in the directory, children physically precede parents, byte-order
# differs from ASCII-fold order, nested extension and Watch each have Info.
items=[(head+'z/f',b'z',F),(head+'PlugIns/Q.appex/Info.plist',b'extension',F),
       (head+'a/b/c',b'hello'*100000,F),(head+'a/',b'',D),(head+'b',b'B',F),
       (head+'Watch/X.app/Info.plist',b'watch',F),(head+'Test',b'fixture-code',X),
       (head+'Empty/',b'',D),(head+'a-0',b'sort',F),(head+'Info.plist',info,F),
       (head+'zero',b'',F),(head+'_CodeSignature/CodeResources',b'synthetic sealed bytes',F)]
original=create('standard',items+[('SwiftSupport/ignored',b'not in app',F)])
original.chmod(0o444);before=hashlib.sha256(original.read_bytes()).hexdigest()
id,r=capture(original);assert r['index']<5000
dest=work/'restored';dest.mkdir();assert run('restore',dest,id)['errno']==0
for path,data,mode,*_ in items:
 p=dest/path.removeprefix('Payload/')
 if mode==D: assert p.is_dir()
 else: assert p.read_bytes()==data and stat.S_IMODE(p.stat().st_mode)==stat.S_IMODE(mode),(p,mode)
assert hashlib.sha256(original.read_bytes()).hexdigest()==before and not (dest/'SwiftSupport').exists()
# Immutable ID already exists: no replace/delete. Original seal still verifies.
collision=run('capture',original,id);assert collision['r']!=0 and collision['sink']==errno.EEXIST
assert run('validate',original,id)['seal']==r['seal']
upcase=create('upcase-app',[(p.replace('Test.app/','Test.APP/',1),d,m) for p,d,m in items])
upper=run('capture',upcase,str(uuid.uuid4()));assert upper['r']==0 and upper['app']=='Test.APP',upper
for label,prefix in [('dot','./Payload/'),('bare',''),('dotbare','./')]:
 v=[(p.replace('Payload/',prefix,1),d,m) for p,d,m in items]
 capture(create(label,[('./',b'',D)]+v if label.startswith('dot') else v))
# App-level identity is not rewritten when its own name contains CJK.
root_u='日本語.app'
vraw=create('unicode-app',[(p.replace('Test.app',root_u,1),d,m) for p,d,m in items])
rapp=run('capture',vraw,str(uuid.uuid4()));assert rapp['r']==0 and rapp['app']==root_u,rapp
# Real ZIP64 local-header and central-directory offsets > 32 GiB, no huge output.
wide=create('wide',items,(32<<30)+1234);_,wr=capture(wide);assert wide.stat().st_size>32<<30 and wr['done']==r['done']
def neg(label,data,reason):return capture(create(label,data),reason)
neg('multiple',items+[('Payload/Other.app/Info.plist',info,F)],10)
neg('nested-only',[(head+'PlugIns/X.appex/Info.plist',info,F)],11)
neg('wrong-layer',[('wrap/'+head+'Info.plist',info,F)],12)
neg('mixed',items+[('Test.app/Info.plist',info,F)],12)
neg('nonapp',[('notes/readme.txt',b'nothing',F)],9)
neg('empty-info',[(head+'Info.plist',b'',F)],14)
neg('bad-info-dir',[(head+'Info.plist/',b'',D)],14)
neg('bad-info-kind',[(head+'Info.plist',b'Other',L)],14)
neg('bad-component',items+[(head+'./extra',b'x',F)],2)
neg('case-alias',items+[(head+'A/other',b'x',F)],2)
neg('type-conflict',items+[(head+'b/other',b'x',F)],2)
with warnings.catch_warnings():
 warnings.simplefilter('ignore',UserWarning);neg('dup',items+[(head+'b',b'x',F)],2)
neg('unsafe-link',items+[(head+'alias',b'../escape',L)],2)
neg('readonly-dir-fallback',items+[(head+'legacydir/',b'',0o40555)],15)
neg('links-fallback',items+[(head+'alias',b'a/b/c',L)],15)
unicode_items=[(head+'合法资源/音声/e\u0301cole.txt',b'original-byte-content',F),
               (head+'Café/日本語.txt',b'another fixture',F),(head+'Straße',b'fold',F)]
uv,ur=capture(create('unicode-direct',items+unicode_items))
ud=work/'unicode-restored';ud.mkdir();assert run('restore',ud,uv)['errno']==0
for p,data,_ in unicode_items:
 assert (ud/p.removeprefix('Payload/')).read_bytes()==data
for alias in ['CAFE\u0301/別.txt','STRASSE','合法资源/音声/École.TXT']:
 neg('confusable-'+str(len(alias)),items+unicode_items+[(head+alias,b'overlap',F)],2)
# A non-ASCII spelling without ZIP's UTF-8 flag is ambiguous. Never
# reinterpret it as UTF-8 just because this particular byte string parses.
legacy=create('legacy-unicode-bits',items+[(head+'音声',b'own',F)])
with zipfile.ZipFile(legacy) as zz:
 off=zz.getinfo(head+'音声').header_offset; cd=zz.start_dir
b=bytearray(legacy.read_bytes())
struct.pack_into('<H',b,off+6,struct.unpack_from('<H',b,off+6)[0]&~0x800)
while b[cd:cd+4]==b'PK\x01\x02':
 name,extra,comment=struct.unpack_from('<HHH',b,cd+28)
 if b[cd+46:cd+46+name]==(head+'音声').encode():
  struct.pack_into('<H',b,cd+8,struct.unpack_from('<H',b,cd+8)[0]&~0x800);break
 cd+=46+name+extra+comment
else:raise AssertionError("fixture central name not found")
legacy.write_bytes(b);capture(legacy,2)
neg('foreign-extra-fallback',items+[(head+'extra',b'x',F,struct.pack('<HHB',0xcafe,1,1))],15)
neg('supported-extended-mtime',items+[(head+'extra',b'x',F,struct.pack('<HHBI',0x5455,5,1,1780000000))],0)
capture(original,15,{'FAR_BUDGET':'1'})
capture(original,13,{'FAR_RESERVE':str(2**64-1)})
capture(original,8,{'FAR_STOP':'1000'})
changed=create('changed-during-capture',items);capture(changed,7,{'FAR_MUTATE':'1'})
bad=create('badcrc',[(head+'Info.plist',info,F),(head+'Test',b'!unique-CRC-sentinel!',F)])
# Use a standalone stored fixture for controlled single-byte corruption (not an exploit).
with zipfile.ZipFile(bad,'w',compression=zipfile.ZIP_STORED) as z:
 z.writestr(head+'Info.plist',info);z.writestr(head+'Test',b'!unique-CRC-sentinel!')
bytes_=bad.read_bytes();pos=bytes_.index(b'!unique-CRC-sentinel!')
bad.write_bytes(bytes_[:pos]+b'?'+bytes_[pos+1:]);capture(bad,7)
# A non-seekable writer emits a trailing data descriptor (bit 3); adding
# the preamble after close exercises MiniZip's absolute payload position.
# Positive control for bounded direct STORE reads across a partial last chunk.
import io
class StreamingWriter(io.BytesIO):
 def seekable(self):return False
 def seek(self,*args):raise io.UnsupportedOperation('forward-only test writer')
wire=StreamingWriter();content=(bytes(range(251))*2063)+b'last-seven'
with zipfile.ZipFile(wire,'w',compression=zipfile.ZIP_STORED) as z:
 z.writestr(head+'Info.plist',info);z.writestr(head+'big.bin',content)
prefixed=work/'descriptor-sfx.ipa';prefixed.write_bytes(b'owned fixture preamble'+wire.getvalue())
with zipfile.ZipFile(prefixed) as z:
 m=z.getinfo(head+'big.bin');assert m.flag_bits&8 and z.read(m)==content
vid,_=capture(prefixed);dst=work/'restored-descriptor';dst.mkdir()
assert run('restore',dst,vid)['errno']==0 and (dst/'Test.app/big.bin').read_bytes()==content
# Late CRC failure after multiple previously unknown data blocks: no version,
# private stage or newly orphaned CAS objects may survive the transaction.
late=work/'late-crc.ipa'; late_bytes=b'J'*(1<<20)+b'K'*(1<<20)+b'L'*(1<<20)+b'END-CRC-PROBE'
with zipfile.ZipFile(late,'w',compression=zipfile.ZIP_STORED) as z:
 z.writestr(head+'Info.plist',info);z.writestr(head+'x-late',late_bytes)
blob=late.read_bytes();i=blob.index(b'END-CRC-PROBE');late.write_bytes(blob[:i]+b'!'+blob[i+1:])
def objects():return {q.relative_to(store/'objects') for q in (store/'objects').rglob('*') if q.is_file()}
keys=objects();capture(late,7);assert objects()==keys and not (store/'.stage').exists()
for policy in (1,2):
 data=(bytes([65+policy])+b'author-owned-compressible-fixture')*80000
 candidate=create('encoded-'+str(policy),items+[(head+'encoded',data,F)])
 ver,stats=capture(candidate,env={'FAR_ENCODING':str(policy)})
 dst=work/f'restored-encoded-{policy}';dst.mkdir();assert run('restore',dst,ver)['errno']==0
 assert (dst/'Test.app/encoded').read_bytes()==data and 0<stats['new_stored_bytes']<len(data)
local=create('local-name',items);raw=local.read_bytes();pos=raw.index((head+'z/f').encode())
local.write_bytes(raw[:pos]+b'Q'+raw[pos+1:]);capture(local,1)
print(json.dumps({'direct_primary':'Test.app','synthetic_origin_sha256':before,'restored_and_verified_entries':r['entries'],
                  'index_bytes':r['index'],'logical_file_bytes':r['total'],'wide_archive_logical':wide.stat().st_size,
                  'wide_archive_physical':wide.stat().st_blocks*512,'stable_content':True,'expected_errors_and_fallbacks':True}))
if os.getenv('FEATHER_DIRECT_30G')=='1':
 import shutil,time,resource
 sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]/'ArchiveIO'))
 from large_boundary import create as make_large
 size=(30<<30)+3
 package=work/'full-30g-logical.ipa';offset=make_large(package,info,size)
 free=shutil.disk_usage(work).free
 assert free>1024**3,'Need at least 1 GiB scratch before optional logical 30 GiB run.'
 # Actual physical volume use may not grow by 512 MiB past this starting
 # point. The CAS writer checks this reserve throughout (each 4 MiB).
 reserve=free-512*(1<<20);assert package.stat().st_blocks*512 < (1<<20)
 def used(p):
  return sum(x.stat().st_blocks*512 for x in [p,*p.rglob('*')] if not x.is_symlink())
 old=used(store);v=str(uuid.uuid4());start=time.monotonic()
 result=run('capture',package,v,{'FAR_RESERVE':str(reserve)})
 elapsed=time.monotonic()-start
 assert result['r']==0 and result['commit']==1 and result['app']=='Virtual.app',result
 assert result['done']==result['total']==size+len(info)
 start=time.monotonic();verification=run('validate',package,v); vt=time.monotonic()-start
 assert verification['errno']==0 and verification['seal']==result['seal']
 added=used(store)-old
 assert added<512*(1<<20)
 print(json.dumps({'fixture':'full_30GiB_logical_stored_zero_member_direct_ingest_no_materialization','logical_member_bytes':size,
                   'zip_logical_bytes':package.stat().st_size,'zip_allocated_bytes':package.stat().st_blocks*512,
                   'actual_free_at_start':free,'minimum_remaining_free':reserve,'source_central_offset':offset,
                   'cas_incremental_allocated_bytes':added,'verified_all_regular_bytes':result['done'],'index_bytes':result['index'],
                   'capture_seconds':round(elapsed,3),'full_cas_validation_seconds':round(vt,3),'seal':result['seal']}))
