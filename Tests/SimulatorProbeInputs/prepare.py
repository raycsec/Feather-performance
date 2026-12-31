"""Fetch exactly one public pin, materialize only the genuine simulator framework, attest before publication.

No full SPM graph, default git configuration, credentials or alternative URL/revision. All writable
paths belong to one disposable staging directory. A refused/unsupported sparse fetch is an error.
"""
import argparse, hashlib, json, os, pathlib, platform, plistlib, re, signal, stat, subprocess, sys, tempfile, time, urllib.parse
P=pathlib.Path
ROOT=P(__file__).resolve().parents[2]
URL="https://github.com/krzyzanowskim/OpenSSL"
REV="623c84da314e85363236507ca38a4bde65df21c3"
VERSION="3.3.3001"
XC="Frameworks/OpenSSL.xcframework"
SLICE="ios-arm64_x86_64-simulator"
INFO=XC+"/Info.plist"
FRAME=XC+"/"+SLICE+"/OpenSSL.framework"
FOLDER="feather-p8-probe-spm"
class Fail(Exception):pass
def must(ok,msg):
    if not ok:raise Fail(msg)
def lockpins(root):
    rels=['Feather.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved','Feather.xcworkspace/xcshareddata/swiftpm/Package.resolved']
    for rel in rels:
        d=json.loads((root/rel).read_bytes())
        candidates=[p for p in d['pins'] if p['identity']=='openssl']
        must(len(candidates)==1,'ambiguous-project-pin');p=candidates[0]
        must(p.get('kind')=='remoteSourceControl' and p.get('location')==URL and
             p.get('state')=={'version':VERSION,'revision':REV},'wrong-project-pin')
def usage(root):
    size=0;count=0
    for base,_,names in os.walk(root,followlinks=False):
        for n in names:
            try:s=(P(base)/n).lstat();size+=s.st_size;count+=1
            except FileNotFoundError:pass
            if count>4000:raise Fail('staging-file-limit')
    return size
def execute(argv,stage,env,deadline,watch=None,cap=None,read=False):
    print('P8_PIN',stage,flush=True)
    with tempfile.TemporaryFile() as stdout,tempfile.TemporaryFile() as stderr:
        proc=subprocess.Popen(list(map(str,argv)),stdin=subprocess.DEVNULL,stdout=stdout,stderr=stderr,
                              env=env,start_new_session=True)
        try:
            while proc.poll() is None:
                if time.monotonic()>=deadline:raise Fail(stage+'-timeout')
                if watch and usage(watch)>cap:raise Fail(stage+'-disk-limit')
                try:proc.wait(timeout=min(1.0,max(.01,deadline-time.monotonic())))
                except subprocess.TimeoutExpired:pass
            if watch and usage(watch)>cap:raise Fail(stage+'-disk-limit')
            if proc.returncode:
                # Classify without printing raw URLs, auth headers or activity data.
                stderr.seek(0);msg=stderr.read(8192).lower()
                reason='network' if any(s in msg for s in (b'could not resolve',b'timed out',b'could not connect',b'tls',b'network',b'connection reset')) else 'tool'
                raise Fail(f'{stage}-{reason}-exit-{proc.returncode}')
            if read:
                stdout.seek(0);out=stdout.read(2<<20);must(not stdout.read(1),'unexpected-command-output');return out
        finally:
            if proc.poll() is None:
                try:os.killpg(proc.pid,signal.SIGKILL)
                except ProcessLookupError:pass
                proc.wait(timeout=10)
def cleanenv(home,local=False):
    # In particular no GitHub tokens, credential helpers, global insteadOf, or host keychain.
    transport={}
    if not local:
        # Keep the runner's established TLS/proxy transport when needed, never
        # forward proxy auth, credential helpers, repo tokens or a user git config.
        val=os.environ.get('https_proxy') or os.environ.get('HTTPS_PROXY')
        if val:
            x=urllib.parse.urlsplit(val)
            if x.scheme in ('http','https') and x.hostname and not x.username and not x.password and not x.query and not x.fragment and x.path in ('','/'):
                transport['https_proxy']=val
        if os.environ.get('SSL_CERT_FILE'):transport['SSL_CERT_FILE']=os.environ['SSL_CERT_FILE']
    return {**transport,'PATH':os.environ.get('PATH','/usr/bin:/bin'),'HOME':str(home),'LC_ALL':'C','GIT_CONFIG_NOSYSTEM':'1',
            'GIT_CONFIG_GLOBAL':os.devnull,'GIT_TERMINAL_PROMPT':'0','GIT_ASKPASS':'/usr/bin/false','GIT_LFS_SKIP_SMUDGE':'1',
            'GIT_ALLOW_PROTOCOL':'file' if local else 'https','GIT_NO_REPLACE_OBJECTS':'1',
            **({'DEVELOPER_DIR':os.environ['DEVELOPER_DIR']} if 'DEVELOPER_DIR' in os.environ else {})}
def acquire(dest,source,revision,*,synthetic=False,seconds=200):
    # The CLI below always passes URL and REV. File transport exists only for isolated local unit controls.
    if synthetic:must(source.startswith('file:///') and re.fullmatch('[0-9a-f]{40}',revision),'bad-fixture')
    else:must((source,revision)==(URL,REV),'unapproved-source')
    repo=dest/'checkouts/OpenSSL';repo.mkdir(parents=True)
    home=dest/'empty-git-home';home.mkdir();env=cleanenv(home,synthetic);end=time.monotonic()+seconds
    flags=['git','-c','credential.helper=','-c','http.followRedirects=false','-c','core.hooksPath='+os.devnull,
           '-c','protocol.version=2','-c','http.lowSpeedLimit=128','-c','http.lowSpeedTime=25','-C',repo]
    def g(stage,*args,read=False,cap=128<<20):return execute(flags+list(args),stage,env,end,repo,cap,read)
    g('init','init','-q','--template=')
    g('fixed-origin','remote','add','origin',source)
    for k,v in [('remote.origin.promisor','true'),('remote.origin.partialclonefilter','blob:none'),
                ('core.sparseCheckout','true'),('core.sparseCheckoutCone','false')]:
        g('configure-sparse','config','--local',k,v)
    (repo/'.git/info').mkdir(exist_ok=True);(repo/'.git/info/sparse-checkout').write_text('/'+INFO+'\n/'+FRAME+'/\n')
    g('fetch-one-public-commit','fetch','--quiet','--no-tags','--depth=1','--no-recurse-submodules','--filter=blob:none','origin',revision,cap=6<<20)
    must(g('verify-commit','rev-parse','--verify','FETCH_HEAD^{commit}',read=True).decode().strip()==revision,'wrong-fetched-commit')
    types=g('require-blobless-initial-pack','cat-file','--batch-all-objects','--batch-check=%(objecttype)',read=True).splitlines()
    must(types and set(types)<= {b'commit',b'tree'} and types.count(b'commit')==1,'unsupported-blob-filter')
    g('materialize-simulator-only','checkout','-q','--detach',revision)
    return verify_bytes(repo,revision)
def verify_bytes(repo,revision=REV):
    # No later hash/inventory call can cause a missing blob to be fetched.
    must(repo.is_dir() and not repo.is_symlink() and not repo.parent.is_symlink() and (repo/'.git').is_dir() and not (repo/'.git').is_symlink(),'wrong-checkout-path')
    env=cleanenv(repo.parent.parent/'empty-git-home');end=time.monotonic()+25
    def g(stage,*args,read=False):
        return execute(['git','-c','core.hooksPath='+os.devnull,'-C',repo,*args],stage,env,end,read=read)
    # Offline from here: all bytes necessary for the two simulator probes must already exist.
    env['GIT_ALLOW_PROTOCOL']='';env['GIT_NO_LAZY_FETCH']='1'
    must(g('verify-head','rev-parse','--verify','HEAD^{commit}',read=True).decode().strip()==revision,'wrong-materialized-commit')
    raw=g('inventory-pinned-slice','ls-tree','-r','-z',revision,'--',INFO,FRAME,read=True);expected={}
    for rec in raw.split(b'\0'):
        if not rec:continue
        h,path=rec.split(b'\t',1);mode,kind,oid=h.decode('ascii').split();name=path.decode('ascii')
        must(kind=='blob' and mode in ('100644','100755') and (name==INFO or name.startswith(FRAME+'/')) and
             re.fullmatch(r'[A-Za-z0-9_.+/-]+',name) and not set(P(name).parts)&{'..','.git'},'not-a-plain-framework-file')
        expected[name]=(mode,oid)
    must(3<=len(expected)<=1600,'unexpected-file-count')
    actual=set()
    for d,dirs,names in os.walk(repo,followlinks=False):
        if P(d)==repo:dirs[:]=[k for k in dirs if k!='.git']
        for n in dirs:must(not (P(d)/n).is_symlink(),'unexpected-directory-link')
        for n in names:actual.add((P(d)/n).relative_to(repo).as_posix())
    must(set(expected)==actual,'extra-or-missing-working-file')
    paths=sorted(actual);total=0
    for path in paths:
        u=repo/path;s=u.lstat()
        must(stat.S_ISREG(s.st_mode) and s.st_nlink==1 and bool(s.st_mode&0o111)==(expected[path][0]=='100755'),'unexpected-mode')
        total+=s.st_size
    must(0<total<=64<<20,'slice-byte-limit')
    hashes=g('verify-all-original-blobs','hash-object','--no-filters','--',*paths,read=True).decode().splitlines()
    must(hashes==[expected[path][1] for path in paths],'changed-pinned-bytes')
    must(not g('clean-sparse-checkout','status','--porcelain','--untracked-files=all',read=True),'dirty-checkout')
    x=plistlib.loads((repo/INFO).read_bytes())
    libs=[v for v in x['AvailableLibraries'] if v.get('SupportedPlatform')=='ios' and v.get('SupportedPlatformVariant')=='simulator']
    must(len(libs)==1 and libs[0]['LibraryIdentifier']==SLICE and libs[0]['LibraryPath']=='OpenSSL.framework' and
        libs[0]['BinaryPath']=='OpenSSL.framework/OpenSSL' and set(libs[0]['SupportedArchitectures'])=={'arm64','x86_64'},'not-pinned-dual-simulator')
    fw=repo/FRAME
    must(any((p/'cms.h').is_file() and (p/'evp.h').is_file() for p in (fw/'Headers',fw/'Headers/openssl')),'missing-metadata-headers')
    binary=fw/'OpenSSL'
    with binary.open('rb') as f:digest=hashlib.file_digest(f,'sha256').hexdigest()
    return binary,{'checkout':revision,'pinnedFileCount':len(paths),'sliceWorkingBytes':total,'binarySHA256':digest,
                   'declaredPlatform':'iOS Simulator','declaredArchitectures':['arm64','x86_64']}
def verify_consumer(dest):
    must(dest.name==FOLDER and dest.is_dir() and not dest.is_symlink() and not (dest/'checkouts').is_symlink(),'wrong-input-root')
    lockpins(ROOT)
    return verify_bytes(dest/'checkouts/OpenSSL')
def actual_platform(binary,env):
    end=time.monotonic()+25
    for arch in ('arm64','x86_64'):
        execute(['xcrun','lipo',binary,'-verify_arch',arch],'verify-arch-'+arch,env,end)
        data=execute(['xcrun','vtool','-arch',arch,'-show-build',binary],'verify-platform-'+arch,env,end,read=True).decode()
        must(any(l.split()==['platform','IOSSIMULATOR'] for l in data.splitlines()),'not-an-ios-simulator-image')
def main():
    ap=argparse.ArgumentParser();ap.add_argument('--destination',required=True,type=P);ap.add_argument('--report',required=True,type=P);a=ap.parse_args();dest=a.destination.absolute();report=a.report.absolute()
    os.umask(0o077);must(dest.name==FOLDER and not dest.exists() and not dest.is_symlink() and
                         not report.exists() and not report.is_symlink() and dest.parent==report.parent and
                         dest.parent.is_dir() and not dest.parent.resolve().is_relative_to(ROOT),'fresh-private-destination-required')
    if os.getenv('GITHUB_ACTIONS'):
        must(os.environ.get('GITHUB_REPOSITORY','').lower()=='raycsec/feather-performance' and dest.parent==P(os.environ['RUNNER_TEMP']).absolute(),'wrong-ci-origin')
    src=subprocess.check_output(['git','-C',ROOT,'rev-parse','HEAD'],text=True).strip()
    receipt={'schema':1,'source':src,'pin':REV,'outcome':'failed','stage':'prerequisites','packageGraphResolved':False,'newRunner':False}
    try:
        must(src==os.getenv('GITHUB_SHA',src) and not subprocess.check_output(['git','-C',ROOT,'diff','--name-only','HEAD','--','.github/workflows/feather-performance.yml','Tests/SimulatorProbeInputs','Feather.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved','Feather.xcworkspace/xcshareddata/swiftpm/Package.resolved']),'dirty-or-mismatched-source')
        must(sys.platform=='darwin' and platform.machine()=='x86_64','intel-macos-probe-host-required')
        lockpins(ROOT);receipt['stage']='fetch-and-attest'
        with tempfile.TemporaryDirectory(prefix='feather-probe-input-',dir=dest.parent) as td:
            stage=P(td)/'input';stage.mkdir()
            binary,meta=acquire(stage,URL,REV);receipt.update(meta)
            receipt['stage']='system-platform-check';actual_platform(binary,cleanenv(stage/'empty-git-home'))
            stage.rename(dest)
        receipt.update(outcome='passed',stage='ready',platformCheckedWithAppleTools=True)
        return 0
    except (Fail,KeyError,ValueError,OSError,subprocess.SubprocessError) as e:
        receipt['reason']=str(e) if isinstance(e,Fail) else type(e).__name__;return 1
    finally:
        with report.open('x') as f:json.dump(receipt,f,indent=2);f.write('\n')
        print('P8_PIN_RESULT',receipt['outcome'],receipt['stage'],receipt.get('reason',''),flush=True)
if __name__=='__main__':sys.exit(main())
