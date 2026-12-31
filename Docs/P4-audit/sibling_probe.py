"""Tiny ordinary single-app parent fixture; compares metadata-only parent edits to ambiguity."""
import pathlib,ctypes as c,tempfile,subprocess,os,sys,errno,hashlib,json
p=pathlib.Path;r=p(sys.argv[1]).resolve()/'Feather/Utilities/ExternalAppTree';ptr=c.c_void_p
with tempfile.TemporaryDirectory() as d:
 t=p(d);so=t/'tree.so';subprocess.run(['cc','-O2','-shared','-fPIC',str(r/'FeatherExternalAppTree.c'),'-pthread','-o',str(so)],check=True)
 l=c.CDLL(str(so));l.fe_app_tree_select.argtypes=[c.c_char_p,c.POINTER(ptr),ptr,ptr];l.fe_app_tree_validate.argtypes=[ptr,ptr,ptr];l.fe_app_tree_close.argtypes=[ptr]
 out={}
 for row in ('parent_add_note','app_add_note','parent_remove_note','parent_second_app','parent_changed_asset','parent_mode'):
  folder=t/row;folder.mkdir();app=folder/'Single.app';app.mkdir();f=app/'asset.txt';f.write_bytes(b'original tiny resource');sel=(app if row=='app_add_note' else folder)
  note=folder/'note.txt';
  if row=='parent_remove_note':note.write_text('old note')
  tree=ptr(); assert l.fe_app_tree_select(os.fsencode(sel),c.byref(tree),None,None)==0;assert l.fe_app_tree_validate(tree,None,None)==0
  if row in ('parent_add_note','app_add_note'):note.write_text('unrelated')
  elif row=='parent_remove_note':note.unlink()
  elif row=='parent_second_app':(folder/'Second.app').mkdir()
  elif row=='parent_changed_asset':f.write_bytes(b'new tiny resource')
  else:folder.chmod(0o750)
  rc=l.fe_app_tree_validate(tree,None,None);l.fe_app_tree_close(tree);out[row]=errno.errorcode.get(rc,'OK')
 print(json.dumps(out,indent=2));assert out['parent_second_app']!='OK' and out['parent_changed_asset']!='OK' and out['parent_mode']!='OK'
