"""Test real ad hoc CodeDirectory generation for our own inert fixture; not a device signer."""
import hashlib,json,pathlib,platform,plistlib,re,shutil,struct,subprocess,sys
ROOT=pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'Tests'/'Integration'))
from macho import inspect
tmp,out=map(pathlib.Path,sys.argv[1:3])
base,zrev=sys.argv[3:5]
def sha(data): return hashlib.sha256(data).hexdigest()
def check_signed(path, app):
    data=path.read_bytes()
    assert data[:4]==b'\xcf\xfa\xed\xfe'
    count=struct.unpack_from('<I',data,16)[0]
    pos=32; sig=None
    for i in range(count):
        cmd,n=struct.unpack_from('<II',data,pos)
        assert n>=8 and pos+n<=len(data)
        if cmd==0x1d:
            assert sig is None
            sig=struct.unpack_from('<II',data,pos+8)
        pos+=n
    assert sig is not None
    off,n=sig
    assert off+n<=len(data)
    superblob=data[off:off+n]
    magic,length,count=struct.unpack_from('>III',superblob)
    assert magic==0xfade0cc0 and length<=n and 1<=count<=16
    blobs={}
    for i in range(count):
        kind,at=struct.unpack_from('>II',superblob,12+i*8)
        m,size=struct.unpack_from('>II',superblob,at)
        assert kind not in blobs and at+size<=length
        blobs[kind]=superblob[at:at+size]
    dirs=[]
    assert 0 in blobs and 0x1000 in blobs
    for kind in (0,0x1000):
        b=blobs[kind]
        magic,sz,version,flags,hashoff,identoff,special,pages,limit=struct.unpack_from('>9I',b)
        hashsize,hashtype,_,shift=struct.unpack_from('>4B',b,36)
        digest={1:hashlib.sha1,2:hashlib.sha256}[hashtype]
        assert magic==0xfade0c02 and sz==len(b) and flags&2 and limit==off and shift==12
        assert digest().digest_size==hashsize and hashoff+pages*hashsize<=sz
        assert (limit+4095)//4096==pages
        assert b[identoff:].split(b'\0',1)[0]==b'org.example.feathercompat.unsigned'
        for i in range(pages):
            got=b[hashoff+i*hashsize:hashoff+(i+1)*hashsize]
            assert got==digest(data[i*4096:min((i+1)*4096,limit)]).digest()
        for i,member in ((1,'Info.plist'),(3,'_CodeSignature/CodeResources')):
            assert special>=i and hashoff>=i*hashsize
            got=b[hashoff-i*hashsize:hashoff-(i-1)*hashsize]
            assert got==digest((app/member).read_bytes()).digest()
        dirs.append({'hashType':hashtype,'codePageCount':pages,'codeAndInfoAndResourceSealMatched':True})
    # Ad hoc must not contain a CMS that could be mistaken for real developer signing.
    assert 0x10000 not in blobs
    with path.open('rb') as f: sections=inspect(f,len(data),sections=True)
    return dirs,sections
src=tmp/'fresh'/'Inert.app'
src.mkdir(parents=True)
exe=src/'Inert'
shutil.copy2(tmp/'inert',exe)
(src/'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'org.example.feathercompat.unsigned','CFBundleExecutable':'Inert',
    'CFBundleName':'Inert test','CFBundleVersion':'1','CFBundleShortVersionString':'1.0','CFBundlePackageType':'APPL'}))
(src/'notes.txt').write_text('Only an inert test. No credentials, install or execution.\n')
source_files={p.name:sha(p.read_bytes()) for p in src.iterdir()}
with exe.open('rb') as f: before=inspect(f,exe.stat().st_size,sections=True)
assert len(before)==1 and not before[0]['has_lc_code_signature']
rows=[]
for side,mode,missing,want in [('original','adhoc',False,True),('candidate','adhoc',False,True),
      ('original','adhoc',True,False),('candidate','adhoc',True,False),('candidate','reviewed-noidentity',False,False)]:
    dest=tmp/f'{side}-{mode}-{missing}'/'Inert.app'
    shutil.copytree(src,dest)
    if missing:(dest/'Inert').unlink()
    original_input={p.name:sha(p.read_bytes()) for p in dest.iterdir()}
    p=subprocess.run([str(tmp/(side+'-sign')),mode,str(dest)],capture_output=True,text=True,cwd=tmp,timeout=60)
    assert p.returncode==0, (side,mode,p.returncode)
    line=re.sub(r'\x1b\[[0-9;]*m','',p.stdout.strip().splitlines()[-1])
    assert line.startswith('FIXTURE_RESULT 1 '), (side,mode,line)
    signed=line.endswith(' 1')
    assert signed==want, (side,mode,missing,line,p.stdout,p.stderr)
    row={'implementation':side,'mode':mode,'missingExecutable':missing,'inputSHA256':original_input,'nativeSignFolderReturn':signed,
         'verifiedAppleDeveloperSigning':False,'physicalDeviceInstall':False}
    if signed:
        dirs,after=check_signed(dest/'Inert',dest)
        assert after[0]['section_sha256']==before[0]['section_sha256']
        assert sha((dest/'notes.txt').read_bytes())==source_files['notes.txt']
        row.update(codeDirectories=dirs,definedSectionsUnchanged=True,resourceFileUnchanged=True)
    rows.append(row)
assert {p.name:sha(p.read_bytes()) for p in src.iterdir()}==source_files
assert rows[0]['inputSHA256']==rows[1]['inputSHA256'] and rows[2]['inputSHA256']==rows[3]['inputSHA256']
rec={'schema':1,'sourceCommit':subprocess.check_output(['git','-C',str(ROOT),'rev-parse','HEAD'],text=True).strip(),
     'upstreamCommit':base,'pinnedZsign':zrev,'host':platform.system()+' '+platform.machine(),
     'scope':'Actual native SignFolder ad hoc generation only, independently checked page and Info/resources slot digests. No identity, CMS, Apple trust, app execution or device install. Candidate reviewed path must reject no identity.',
     'cases':rows}
with out.open('x') as f:json.dump(rec,f,indent=2);f.write('\n')
