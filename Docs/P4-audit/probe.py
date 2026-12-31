"""Read-only native P3 functional and latency checks; uses tiny generated resources only. No HTTP/iOS."""
import ctypes as C,tempfile,pathlib,hashlib,zlib,time,statistics as S,subprocess,sys,json,os
root=pathlib.Path(sys.argv[1]).resolve() if len(sys.argv)>1 else pathlib.Path(__file__).resolve().parents[2];sys.path.insert(0,str(root/'Tests/VirtualOTA'));import test_virtual as v
def one(run,reps=7):
 ts=[]
 for i in range(reps):
  t=time.perf_counter_ns();run();ts.append((time.perf_counter_ns()-t)/1e6)
 return {'median_ms':round(S.median(ts),4),'min_ms':round(min(ts),4),'max_ms':round(max(ts),4),'n':len(ts)}
with tempfile.TemporaryDirectory() as d:
 p=pathlib.Path(d); so=p/'t.so'
 subprocess.run(['cc','-O2','-Wall','-Wextra','-Werror','-shared','-fPIC',str(root/'Feather/Backend/Server/VirtualStore.c'),str(root/'Feather/Utilities/ExternalAppTree/FeatherExternalAppTree.c'),str(root/'Tests/VirtualOTA/pread_fault.c'),'-Wl,--wrap=pread','-Wl,--wrap=pread64','-lz','-lcrypto','-pthread','-o',str(so)],check=True)
 lib=v.bind(so)
 out={'code':subprocess.check_output(['git','-C',str(root),'rev-parse','--short','HEAD'],text=True).strip(),'env':'Linux; cache warm within each fixture; native validation before+after one 32-byte read, not network or iPhone; synthetic files contain small text. No validation omitted from delivery; bare read is cost attribution only.','names':{},'range':[]}
 import errno
 for n in ['scene.txt','场景.txt','école.txt','音声.txt']:
  a=p/'Names.app';a.mkdir(exist_ok=True);f=a/n;f.write_bytes(b'original harmless fixture\n')
  tree=C.c_void_p();rc=lib.fe_app_tree_open(os.fsencode(a),C.byref(tree),None,None)
  out['names'][n]={'rc':rc,'errno':errno.errorcode.get(rc,'OK')}
  if tree.value:lib.fe_app_tree_close(tree)
  f.unlink()
 for k in [1,256,4096]:
  a=p/f'Plain{k}.app';a.mkdir()
  for i in range(k):
   sub=a/('group-%02d'%(i//128));sub.mkdir(exist_ok=True);(sub/f'f-{i:08d}.txt').write_bytes(b'original small synthetic resource.\n')
  with v.Archive(lib,a) as z:
   assert z.rc==0
   def validate():assert lib.fe_vzip_validate(z.zip)==0
   def baseline_read():assert z.read(0,32)[:4]==b'PK\x03\x04'
   def realistic():validate();baseline_read();validate()
   out['range'].append({'regulars':k,'size':z.size,'memory_index_plus_scratch':lib.fe_vzip_index_bytes(z.zip),'single_tree_validation':one(validate),'read_32_bytes':one(baseline_read),'bracketed_read_ms':one(realistic)})
 print(json.dumps(out,indent=2,ensure_ascii=False))
