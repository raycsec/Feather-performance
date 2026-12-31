"""Fixed functional assertions over synthetic inputs. No private material or host paths in reports."""
import hashlib,json,pathlib,subprocess,sys
P=pathlib.Path
root,probe,native,mode,output=map(str,sys.argv[1:]);r=P(root)
assert mode in ('modern','baseline33')
m=json.loads((r/'manifest.json').read_text());leaf=m['leaf'].upper()
classic=['modern','outer-ber','wide-ber'];adv=['pbmac1','pbmac1-default-omitted','pbmac1-default-explicit'];assert all((r/(f+'.p12')).is_file() for f in adv)
def observation(f,variant='untouched',password='correct'):
    s=subprocess.check_output([probe,variant,str(r/(f+'.p12')),password],text=True,timeout=30).split()
    return int(s[0]),int(s[1]),s[2]
def stage(f,password='correct',variant='untouched'):
    return tuple(map(int,subprocess.check_output([probe,variant,str(r/(f+'.p12')),password,'stage'],text=True,timeout=30).split()))
# Multiple authenticated declarations are evidence about the container, not an attribution
# of the failure to AES. No string or private OID obtained from the file is displayed.
assert stage('authenticated-content-unavailable')==(-3,2,2|32|64|512)
assert stage('authenticated-content-unavailable','intentionally-wrong')==(-2,0,0)
assert stage('diagnostic-budget')==(-3,0,2)  # no unbounded second verification; stage cannot be claimed
if mode=='modern': assert stage('pbmac1-authenticated-content-unavailable')==(-3,2,16|32|64|512)
assert stage('unknown-scheme')==(-3,1,0)
assert stage('modern',variant='policy-denies')==(-3,1,2)
assert stage('modern','intentionally-wrong')==(-2,0,0)
assert stage('damaged-mac')==(-2,0,0)
rows=[]
for f in classic+adv:
    shape,status,digest=observation(f);supported=mode=='modern' or f in classic
    assert shape==3 and ((status,digest)==(1,leaf) if supported else (status,digest)==(-7,'-')),(f,shape,status)
    if supported:assert observation(f,password='intentionally-wrong')[1:]==(-2,'-')
    assert observation(f,'policy-denies')[1] in (-3,-7)
    if supported: assert stage(f)[1:]==(0,0)
    else: assert stage(f)[0]==-7
    assert observation(f,'absent-first')[1] in (-3,-7)  # do not silently replace caller-wide policy/context
    # Test the direct and ordinary before/after native reader, not signing or install.
    lines=subprocess.run([native,root,f,'cold'],text=True,capture_output=True,check=True,timeout=40).stdout.splitlines()
    vals=[x for x in lines if x.startswith('P9NATIVE ')]
    assert len(vals)==1; loaded,after,binding,attempt=[int(x) for x in vals[0].split()[1:]];assert attempt==0
    assert (loaded,after,binding)==((1,1,1) if supported else (0,-7,0)),(f,loaded,after,binding)
    assert hashlib.sha256((r/(f+'.p12')).read_bytes()).hexdigest()==m['inputs'][f+'.p12']
    rows.append({'case':f,'structuralKind':shape,'verifiedLeafAndPair':supported,'nativeLoadedAndBound':bool(binding),'expectedProtectionUnsupported':not supported,'optionalProviderLoadAttempts':attempt})
for f,expected in [('missing-integrity',-6),('damaged-mac',-2),('cert-only',-4),('no-paired-leaf',-4),('trailing',-1)]:
    assert observation(f)[1:]==(expected,'-'),f
deny=subprocess.run([native,root,'modern','denied'],text=True,capture_output=True,check=True,timeout=40)
assert any(x.strip()=='P9NATIVE 0 -3 0 0' for x in deny.stdout.splitlines()), 'configured policy did not remain in force in native/inspection'
for variant in ('trailing','missing-integrity','damaged-mac','no-paired-leaf'):
    nreject=subprocess.run([native,root,variant,'cold'],capture_output=True,text=True,check=True,timeout=40)
    values=[line.split()[1:] for line in nreject.stdout.splitlines() if line.startswith('P9NATIVE ')]
    assert len(values)==1 and values[0][0]=='0' and values[0][2:] == ['0','0'], (variant,values)
assert observation('unknown-scheme')[1:]==(-3,'-'), 'an unfamiliar integrity scheme is not evidence of a wrong password'
assert sum(1 for k in m['inputs'] if hashlib.sha256((r/k).read_bytes()).hexdigest()!=m['inputs'][k])==0
result={'kind':'synthetic PKCS12 functional interoperability only','expectedCapability':mode,'policy':{'cipher':'AES-256-CBC/PBES2','KDF':'PBKDF2/HMAC-SHA256','iterations':m['pwIterations'],'usesUserIdentity':False,'everSignedOrInstalledApp':False,
        'rewroteInputBytes':False,'legacyProvidersEnabled':False,'deliberatelyRestrictivePolicyRemainedEffective':True,'didNotRestoreDefaultAfterPriorUnavailableCallerProvider':True},'observations':rows,'safeFailureStageCases':{'postIntegrityWithMultipleDeclaredProtections':True,'preIntegrityUnknownScheme':True,'preIntegrityRestrictedPolicy':True,'wrongOrDamagedDoesNotExposeDeclarations':True},'negativeControls':['wrong supplied credential','damaged MAC','no MAC','no private key','unpaired key and leaf','unrecognized synthetic scheme','wrong authorized leaf in profile','explicitly restricted provider selection']}
with open(output,'x') as o:json.dump(result,o,indent=2);o.write('\n')
print('PASS',mode,len(rows),'container variants; unchanged source, exact leaf, required integrity, no optional-provider mutations')
