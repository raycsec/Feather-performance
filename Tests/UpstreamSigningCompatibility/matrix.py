"""No package argument: only fresh original fixture files created by the caller are admissible."""
from pathlib import Path
import datetime, hashlib, json, os, platform, plistlib, shutil, stat, subprocess, sys
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'Tests'/'Integration'))
from macho import inspect
tmp,out=map(Path,sys.argv[1:3]);base,zrev=sys.argv[3:5]
def need(x,why):
    if not x: raise ValueError(why)
def cli(*v): return subprocess.check_output([str(i) for i in v],text=True).strip()
def tree(root):
    # Name, mode, length and content: no timestamps, private locations or user data.
    h=hashlib.sha256()
    for p in sorted(root.rglob('*'),key=lambda x:x.relative_to(root).as_posix()):
        assert not p.is_symlink()
        data=p.read_bytes() if p.is_file() else b''
        row=[p.relative_to(root).as_posix(),'f' if p.is_file() else 'd',stat.S_IMODE(p.stat().st_mode),len(data),hashlib.sha256(data).hexdigest()]
        h.update((json.dumps(row,ensure_ascii=False,separators=(',',':'))+'\n').encode())
    return h.hexdigest()
def fixture(root,bid,exe='Mine',fmt=plistlib.FMT_XML,kind='APPL',src='exe',exists=True):
    root.mkdir(parents=True)
    # CFBundleDisplayName purposely optional. Do not remove the real Info.plist, version or target ID from positives.
    m={'CFBundleIdentifier':bid,'CFBundleName':'Fixture','CFBundleExecutable':exe,'CFBundleVersion':'1','CFBundleShortVersionString':'1.0','CFBundlePackageType':kind}
    if kind=='XPC!':m['NSExtension']={'NSExtensionPointIdentifier':'com.apple.widgetkit-extension'}
    (root/'Info.plist').write_bytes(plistlib.dumps(m,fmt=fmt))
    if exists:shutil.copy2(tmp/src,root/exe)
    (root/'notes.txt').write_text('Entirely synthetic control.\n')
def native(side,root,g):
    result=json.loads(cli(tmp/(side+'-probe'),root,g).splitlines()[-1])
    return {'root':result.get('root'), 'described':result['described'],'enumerated':result['enumerated'],
            'folders':sorted(result['folders'],key=lambda x:x['path']),'files':sorted(result['files']),
            **({'concreteClaimTarget':result['concreteClaimTarget']} if 'concreteClaimTarget' in result else {})}
def sha(p):return hashlib.sha256(Path(p).read_bytes()).hexdigest()
with (tmp/'exe').open('rb') as f: executable=inspect(f,(tmp/'exe').stat().st_size,sections=True)
with (tmp/'lib').open('rb') as f: library=inspect(f,(tmp/'lib').stat().st_size,sections=True)
for img,kind in [(executable,2),(library,6)]:
    need(len(img)==1 and img[0]['cpu']==0x0100000c and img[0]['filetype']==kind and img[0]['section_count']>0 and not img[0]['has_lc_code_signature'],'bad unsigned toolchain specimen')
host='org.example.feathercompat';wid=host+'.widget'; framework=host+'.kit'; prefix='EXAMPLE001'
cases=[
 ('single-exact',{},host,{},True,host),('binary-plist',{'binary':True},host,{},True,host),
 ('unicode-executable',{'unicode':True},host,{},True,host),('embedded-framework',{'framework':True},host,{},True,host),
 ('single-development',{},host,{'get-task-allow':True},True,''),
 ('single-scoped-wildcard',{},'org.example.*',{},True,''),
 ('single-extra-allowlist',{},host,{'aps-environment':'development'},True,''),
 ('host-and-widget-exact-host',{'widget':True},host,{},False,host),
 ('host-and-widget-wildcard',{'widget':True},'org.example.*',{},True,''),
 ('host-and-widget-exact-widget',{'widget':True},wid,{},False,wid),
 ('different-namespace',{},'com.example.other',{},False,'com.example.other'),
 ('missing-executable',{'missing':True},host,{},False,host),
]
rows=[]; profile_inputs={}
for name,layout,rule,extras,can,raw in cases:
    d=tmp/'input'/name; root=d/'Sample.app'; en='原创' if layout.get('unicode') else 'Mine'
    fixture(root,host,en,plistlib.FMT_BINARY if layout.get('binary') else plistlib.FMT_XML,exists=not layout.get('missing'))
    if layout.get('widget'):fixture(root/'PlugIns/Widget.appex',wid,kind='XPC!')
    if layout.get('framework'):fixture(root/'Frameworks/Kit.framework',framework,'Kit',kind='FMWK',src='lib')
    # Fixed fictional metadata shared by both observations; deliberately NOT CMS or an issued profile.
    grant={'Platform':['iOS'],'ApplicationIdentifierPrefix':[prefix],'TeamIdentifier':['TESTTEAM01'],'Name':'Same illustrative name',
           'CreationDate':datetime.datetime(2020,1,1),'ExpirationDate':datetime.datetime(2099,1,1),
           'Entitlements':{'application-identifier':prefix+'.'+rule,'com.apple.developer.team-identifier':'TESTTEAM01',
                           'get-task-allow':False,**extras}}
    p=d/'illustrative.plist';p.write_bytes(plistlib.dumps(grant));meta_hash=sha(p);h=tree(root)
    original=native('original',root,p);need(tree(root)==h and sha(p)==meta_hash,'upstream observer mutated inputs')
    fork=native('candidate',root,p);need(tree(root)==h and sha(p)==meta_hash,'fork observer mutated inputs')
    reviewed=json.loads(cli(tmp/'review',root,p));need(tree(root)==h and sha(p)==meta_hash,'review mutated inputs')
    wanted_files=[] if layout.get('missing') else [en]
    wanted_ids=[]
    if layout.get('widget'):wanted_files+=['PlugIns/Widget.appex/Mine'];wanted_ids+=[wid]
    if layout.get('framework'):wanted_files+=['Frameworks/Kit.framework/Kit'];wanted_ids+=[framework]
    for i in (original,fork):
        need(i['described'] and i['enumerated'] and i['root']==host and sorted(x['id'] for x in i['folders'])==sorted(wanted_ids)
             and i['files']==sorted(wanted_files), name+': native inventory')
    need(reviewed['permitsPreparation']==can and not reviewed['permitsWithNoIdentity'],name+': consent eligibility')
    need(fork['concreteClaimTarget']==raw,name+': native concrete-claim metadata')
    need(sorted(x['id'] for x in reviewed['targets'])==sorted([host]+([wid] if layout.get('widget') else [])),name+': reviewed targets')
    rows.append({'case':name,'sourceTreeSHA256':h,'illustrativeMetadataSHA256':meta_hash,
           'upstreamNativeInventory':original,'forkNativeInventory':{k:v for k,v in fork.items() if k!='concreteClaimTarget'},
           'forkReview':reviewed,'forkNativeConcreteClaimTiedToHost':bool(raw and raw==host),
           'forkHasProvisionableChild':bool(layout.get('widget')),
           'originalIOSSigningReturn':'not-exercised','forkIOSSigningReturn':'not-exercised',
           'verifiedDeviceInstall':False})
    print(name, 'upstream/fork inventory equal;', 'review',can,'; concrete host',bool(raw and raw==host))
need(len({r['sourceTreeSHA256'] for r in rows if r['case'] in ('single-exact','single-development','single-scoped-wildcard','single-extra-allowlist','different-namespace')})==1,'authorization-only controls must share original bytes')
need(len({r['sourceTreeSHA256'] for r in rows if r['case'].startswith('host-and-widget-')})==1,'multi-target controls must share original bytes')
rec={'schema':1,'originalFeather':base,'forkSource':cli('git','-C',ROOT,'rev-parse','HEAD'),'bothZsignGitlinks':zrev,
     'upstreamNativeBundleSourceSHA256':sha(tmp/'original/src/bundle.cpp'),'forkNativeBundleSourceSHA256':sha(ROOT/'Zsign/src/bundle.cpp'),
     'platform':platform.system()+' '+platform.machine(),'toolchain':cli('swiftc','--version').splitlines()[0],'appleDeviceSDKUsed':platform.system()=='Darwin',
     'executableSHA256':sha(tmp/'exe'),'frameworkSHA256':sha(tmp/'lib'),'sourceCodeOwner':'Locally authored inert fixture; never executed.',
     'scope':'Same input, read-only native inventory on two actual source revisions. Current review and native metadata gate additionally observed. No real Apple identity, CMS authorization, full signer return, authenticated signed output, physical device or installation.',
     'cases':rows}
with out.open('x') as f:json.dump(rec,f,ensure_ascii=False,indent=2);f.write('\n')
