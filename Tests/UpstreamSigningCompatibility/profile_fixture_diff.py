"""Same original CMS bytes across stock decode and P10 private store validation."""
import json,hashlib,pathlib,platform,subprocess,sys
tmp,out=map(pathlib.Path,sys.argv[1:3]);base=sys.argv[3]
root=tmp/'inputs'
def sha(path):return hashlib.sha256(path.read_bytes()).hexdigest()
def call(*args):return subprocess.check_output([str(p) for p in args],text=True,timeout=60).strip()
key=sha(root/'modern.p12')
rows=[]
for p in sorted(root.glob('schema-*.cms')):
    before=sha(p)
    stock=call(tmp/'stock',p)
    current=call(tmp/'current',root,p)
    assert sha(p)==before and sha(root/'modern.p12')==key
    good={'schema-full','schema-thin','schema-native','schema-native-binary'}
    expected='registered-reopened-review-allowed' if p.stem in good else 'registered-reopened-review-blocked' if p.stem=='schema-no-platform' else 'rejected:'
    assert current.startswith(expected),(p.stem,current,expected)
    assert stock in ('decoded','rejected')
    rows.append({'name':p.stem,'sharedCMSSHA256':before,'stockOriginalMetadataDecode':stock,'candidateRegistrationAndReopen':current})
    print(p.stem,stock,current)
assert len(rows)==16
rec={'schema':1,'originalFeather':base,'forkSource':call('git','rev-parse','HEAD'),
     'platform':platform.system()+' '+platform.machine(),'sharedPFXSHA256':key,
     'scope':'Unmodified upstream metadata reader source, Foundation import/log stubs only. Not full upstream certificate importer or Apple iOS trust. P10 production validated registration, reopened original bytes and independent review. Local synthetic fixtures only.',
     'rows':rows}
with out.open('x') as f: json.dump(rec,f,indent=2);f.write('\n')
