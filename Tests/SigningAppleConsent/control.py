"""Independent observation; records no profiles, private/public key material, machine names or credentials."""
import hashlib,json,os,pathlib,platform,shutil,subprocess,sys

P=pathlib.Path
sys.path.insert(0,str(P(__file__).resolve().parents[1]/'Integration'))
from macho import inspect

def run(*cmd, check=True):
    return subprocess.run(cmd,check=check,capture_output=True,text=True,
                          env={**os.environ,'LANG':'C','LC_ALL':'C'},timeout=90)
def demand(ok,why):
    if not ok:raise ValueError(why)

def image(p, *, cpus, signed):
    with p.open('rb') as f: sl=inspect(f,p.stat().st_size,sections=True)
    demand(len(sl)==len(cpus) and {s['cpu'] for s in sl}==set(cpus),'unexpected fixture architectures')
    demand(all(s['filetype']==2 and s['has_lc_code_signature'] is signed and s['section_count']>0 for s in sl),
           'unexpected executable, section, or original signing state')
    with p.open('rb') as f:digest=hashlib.file_digest(f,'sha256').hexdigest()
    return {'sha256':digest,'bytes':p.stat().st_size,'architectures':sorted(cpus),'allSlicesSigned':signed}

def make_apple(base,out):
    demand(sys.platform=='darwin','Apple acceptance requires macOS with Xcode')
    # The existing SigningReview runner linked Linked using the actual iPhoneOS SDK.
    phone=out/'phone';shutil.copy2(base/'Linked',phone)
    unsigned=out/'unsignedUniversal';signed=out/'signedUniversal'
    sdk=run('xcrun','--sdk','macosx','--show-sdk-path').stdout.strip()
    # No certificate, no code execution; both macOS slices have valid linked sections.
    run('xcrun','--sdk','macosx','clang','-isysroot',sdk,'-mmacosx-version-min=13.0',
        '-arch','arm64','-arch','x86_64','-Wl,-no_adhoc_codesign',str(base/'own.c'),'-o',str(unsigned))
    arm=0x100000c;x86=0x1000007
    first=image(phone,cpus=[arm],signed=False); second=image(unsigned,cpus=[arm,x86],signed=False)
    for p,archs,plat in [(phone,['arm64'],'IOS'),(unsigned,['arm64','x86_64'],'MACOS')]:
        for arch in archs:
            r=run('/usr/bin/codesign','--display','--architecture',arch,str(p),check=False)
            demand(r.returncode!=0 and 'not signed at all' in r.stderr.lower(),'Apple did not report unsigned')
            outinfo=run('xcrun','vtool','-arch',arch,'-show-build',str(p)).stdout
            demand(any(s.split()==['platform',plat] for s in outinfo.splitlines()),'unexpected platform')
    # Derive the control ONLY from the new unsigned sample. Never re-sign any existing signature.
    shutil.copy2(unsigned,signed)
    run('/usr/bin/codesign','--sign','-','--timestamp=none','--identifier','org.example.local-consent-control',str(signed))
    run('/usr/bin/codesign','--verify','--strict','--all-architectures',str(signed))
    for arch in ['arm64','x86_64']:
        r=run('/usr/bin/codesign','--display','-vvv','--architecture',arch,str(signed))
        demand('Signature=adhoc' in r.stderr,'Apple ad-hoc control not recognized')
    third=image(signed,cpus=[arm,x86],signed=True)
    return {'xcode':run('xcodebuild','-version').stdout.strip(),'platforms':['iPhoneOS','macOS'],
            'phone':first,'unsignedUniversal':second,'signedUniversal':third,'appleVerifiedAllSignedSlices':True}

def main():
    base=P(sys.argv[1]).resolve(); mode=sys.argv[2]; out=base/'p7-samples';out.mkdir()
    if mode=='apple-tools':details=make_apple(base,out)
    else:
        demand(mode=='non-apple-controls' and platform.system()=='Linux','wrong controls')
        # Separate developer test: use original portable fixtures. This is never an Apple proof.
        for original,target in [('Linked','phone'),('all-unsigned','unsignedUniversal'),('opaque-last','signedUniversal')]:
            shutil.copyfile(base/original,out/target)
        details={'platforms':['Linux: portable fixture/control objects only'],'appleVerifiedAllSignedSlices':False}
    receipt=base/'p7-consent-results.json'
    run(str(base/'p7-consent-probe'),str(base),str(receipt),mode)
    data=json.loads(receipt.read_bytes())
    if mode=='apple-tools':
        for k in ('phone','unsignedUniversal','signedUniversal'):
            d=details[k]
            demand(image(out/k,cpus=d['architectures'],signed=d['allSlicesSigned'])==d,
                   'specimen bytes changed during review')
    data['source']=run('git','rev-parse','HEAD').stdout.strip()
    data['independentFixtureVerification']=details
    output=os.environ.get('FEATHER_P7_CONSENT_EVIDENCE')
    if output:
        with open(output,'x') as dest:json.dump(data,dest,indent=2,sort_keys=True);dest.write('\n')
    print(json.dumps(data,indent=2,sort_keys=True))

if __name__=='__main__':main()
