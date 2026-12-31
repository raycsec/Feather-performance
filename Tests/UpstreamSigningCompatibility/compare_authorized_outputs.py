"""Owner-operated macOS **read-only** observation of two already-issued iOS signing outputs.

Does not sign/install/run anything, discover identities, request passwords, change settings or upload a report.
Only use immutable, owned .app trees with the same input and an explicitly chosen no-content-change configuration.
This is a differential witness, not an Apple authorization or device acceptance decision.
"""
import argparse, hashlib, json, os, pathlib, plistlib, re, stat, subprocess, sys, tempfile
P=pathlib.Path
ROOT=P(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'Tests/Integration'))
from macho import THIN,FAT,inspect

class Unsupported(Exception):pass
def required(ok,reason):
    if not ok:raise Unsupported(reason)
def digest(p):
    with p.open('rb') as f:
        return hashlib.file_digest(f,'sha256').hexdigest()
def apple(*args,cwd=None,read=False):
    # Do not place path, certificate names, entitlement values, UDIDs or system console detail in the result.
    r=subprocess.run(args,cwd=cwd,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE if read else subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL,timeout=120,env={**os.environ,'LANG':'C','LC_ALL':'C'})
    required(r.returncode==0,'standard Apple inspection rejected an object or was unavailable')
    return r.stdout if read else b''
def plist_data(blob):
    required(0<len(blob)<=4*1024**2,'missing/oversized public property list')
    data=plistlib.loads(blob)
    required(isinstance(data,dict),'property list was not a dictionary')
    return data
def stableplist(p):
    required(0<p.stat().st_size<=4*1024**2,'missing/oversized Info.plist')
    return plist_data(p.read_bytes())
def material(root):
    required(root.suffix=='.app' and not root.is_symlink() and stat.S_ISDIR(root.stat().st_mode),'expected real app directory, not a link')
    entries={}; fingerprints={}; signed_slices={}; buckets={'provision':{},'targets':{},'images':{},'resources':{}}
    count=0
    def refused(_):raise Unsupported('unreadable directory')
    for folder,dirs,files in os.walk(root,followlinks=False,onerror=refused):
        parent=P(folder)
        for n in dirs+files:
            p=parent/n; rel=p.relative_to(root).as_posix(); st=p.lstat(); count+=1
            required(count<=500_000 and len(rel.encode())<=4096,'unsupported size of inventory')
            required(stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode),'linked or special entry not supported by this witness')
            entries[rel]=('d' if stat.S_ISDIR(st.st_mode) else 'f',stat.S_IMODE(st.st_mode),st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_ctime_ns)
            # Aggregate raw bytes as well as comparing normalized metadata. This is
            # a digest of an extracted tree, never a substituted ZIP/IPA digest.
            raw=digest(p) if stat.S_ISREG(st.st_mode) else ''
            fingerprints[rel]=['d' if stat.S_ISDIR(st.st_mode) else 'f',stat.S_IMODE(st.st_mode),raw]
            if stat.S_ISDIR(st.st_mode):continue
            if '_CodeSignature' in p.relative_to(root).parts:continue
            with p.open('rb') as f:
                magic=f.read(4)
                if magic in THIN or magic in FAT:
                    f.seek(0);slices=inspect(f,st.st_size,sections=True)
                    signed_slices[rel]=tuple(s['has_lc_code_signature'] for s in slices)
                    buckets['images'][rel]=sorted((s['cpu'],s['subtype'],s['filetype'],s['section_count'],s['section_sha256']) for s in slices)
                    continue
            if n=='Info.plist' and (parent==root or parent.suffix in ('.app','.appex','.framework')):
                obj=stableplist(p)
                if parent==root or parent.suffix in ('.app','.appex','.framework'):
                    ex=obj.get('CFBundleExecutable');bid=obj.get('CFBundleIdentifier')
                    required(isinstance(ex,str) and ex not in ('','.','..') and '/' not in ex and '\\' not in ex and isinstance(bid,str) and bid,
                             'bundle has missing or ambiguous metadata')
                    key=parent.relative_to(root).as_posix()
                    buckets['targets'][key]=(bid,(parent/ex).relative_to(root).as_posix())
                buckets['resources'][rel]=(stat.S_IMODE(st.st_mode),hashlib.sha256(plistlib.dumps(obj,fmt=plistlib.FMT_BINARY,sort_keys=True)).hexdigest())
            elif n=='embedded.mobileprovision':
                required(0<st.st_size<=16*1024**2,'unsupported embedded profile')
                buckets['provision'][parent.relative_to(root).as_posix()]=raw
            else:
                buckets['resources'][rel]=(stat.S_IMODE(st.st_mode),raw)
    required('.' in buckets['targets'] and all(ex in buckets['images'] for _,ex in buckets['targets'].values()),'missing target executable')
    buckets['treeDigest']=hashlib.sha256(json.dumps(fingerprints,sort_keys=True,separators=(',',':'),ensure_ascii=False).encode()).hexdigest()
    buckets['previouslySignedImages']=sum(any(sig) for sig in signed_slices.values())
    return buckets,entries
def verify_unchanged(root,entries):
    # Stat check only: caller must own/freeze these inputs throughout; this is not a hostile-directory validator.
    now={}
    def refused(_):raise Unsupported('unreadable directory during reconciliation')
    for folder,dirs,files in os.walk(root,followlinks=False,onerror=refused):
        for n in dirs+files:
            p=P(folder)/n;s=p.lstat();now[p.relative_to(root).as_posix()]=('d' if stat.S_ISDIR(s.st_mode) else 'f',stat.S_IMODE(s.st_mode),
                                                                       s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns)
    required(now==entries,'input changed during observation')
def signed(root,meta):
    claims={};leafs={}
    provisionable={ex for k,(_,ex) in meta['targets'].items() if k=='.' or k.endswith(('.appex','.app'))}
    apple('/usr/bin/codesign','--verify','--strict','--deep','--all-architectures',str(root))
    paths={ex:(root/target) for target,(_,ex) in meta['targets'].items()}
    for executable in sorted(meta['images']):
        ident=paths.get(executable,root/executable)
        apple('/usr/bin/codesign','--verify','--strict','--all-architectures',str(ident))
        archs=apple('xcrun','lipo','-archs',str(root/executable),read=True).decode().split()
        required(archs and len(archs)<=64 and all(re.fullmatch(r'[A-Za-z0-9_]+',a) for a in archs),'unsupported architecture inventory')
        for arch in archs:
            key=(executable,arch);common=['/usr/bin/codesign','--display','--architecture',arch]
            with tempfile.TemporaryDirectory(prefix='Feather-public-cert-') as d:
                # Per TN3161 the public leaf is codesign0 in the private working directory. No Keychain retrieval.
                apple(*common,'--extract-certificates',str(ident),cwd=d)
                leaf=P(d)/'codesign0';required(leaf.is_file() and 0<leaf.stat().st_size<2**20,'no certificate-backed output; not a developer-signing comparison')
                leafs[key]=digest(leaf)
            blob=apple(*common,'--entitlements','-','--xml',str(ident),read=True)
            ent=plist_data(blob) if blob.strip() else None
            if executable in provisionable:
                appid=ent.get('application-identifier') if ent else None
                required(isinstance(appid,str) and bool(appid) and '*' not in appid,'cannot observe concrete signed app identity')
            claims[key]='no-claims-data-reported' if ent is None else hashlib.sha256(plistlib.dumps(ent,fmt=plistlib.FMT_BINARY,sort_keys=True)).hexdigest()
    target_apps={k for k in meta['targets'] if k=='.' or k.endswith(('.appex','.app'))}
    required(target_apps.issubset(meta['provision']), 'a target has no embedded provisioning profile; receipt cannot establish identical authorization materials')
    return claims,leafs
def report(source,original,current):
    views=[]; stamps=[]
    for root in [source,original,current]:
        meta,entries=material(root);views.append(meta);stamps.append(entries)
    src,old,new=views
    oc,ol=signed(original,old);nc,nl=signed(current,new)
    for root,entries in zip([source,original,current],stamps):verify_unchanged(root,entries)
    checks={'sameTargetsAndExecutableNames':src['targets']==old['targets']==new['targets'],
            'sameMachOArchitecturesAndDefinedSectionContents':src['images']==old['images']==new['images'],
            'sameNonSignatureResourceContentAndFileModes':src['resources']==old['resources']==new['resources'],
            'sameEmbeddedProfileBytesByTargetInBothOutputs':old['provision']==new['provision'],
            'samePublicLeafPerImageAndSliceBetweenOutputs':ol==nl,'sameReadableEntitlementsByImageAndSliceBetweenOutputs':oc==nc}
    # A source tree need not itself have a signature; never interpret absent old claims as authorization.
    return {'schema':1,'appleCodeIntegrityCheckedForBothOutputs':True,'objectsInSource':len(src['targets']),
            'imagesInSource':len(src['images']),'sourceImagesWithOriginalSignature':src['previouslySignedImages'],
            'originalSignedClaimsRequireSeparatePreservationReview':bool(src['previouslySignedImages']),
            'unpackedTreeSHA256':{'input':src['treeDigest'],'originalOutput':old['treeDigest'],'forkOutput':new['treeDigest']},
            'observations':checks,'comparisonsMatched':all(checks.values()),
            'sourceArtifactAndBuildProvenanceAttested':False,'priorSignedEntitlementsPreservationIndependentlyAttested':False,
            'revocationAndAppleAuthorizationConfirmed':False,'physicalInstallOrLaunchObserved':False}
def main():
    p=argparse.ArgumentParser(description=__doc__)
    for n in ('source','upstream-output','fork-output','output'):p.add_argument('--'+n,required=True,type=P)
    a=p.parse_args()
    if sys.platform!='darwin':p.error('Existing certificate-backed iOS outputs and Apple tools on macOS are required.')
    roots=[x.absolute() for x in (a.source,a.upstream_output,a.fork_output)]
    for r in roots:
        required(r.exists() and not r.is_symlink(),'missing input or linked root')
    roots=[r.resolve() for r in roots];dest=a.output.absolute()
    required(len(set(roots))==3 and all(not r.is_relative_to(o) for r in roots for o in roots if r!=o),'use three separate, non-nested roots')
    required(not dest.exists() and not any(dest.resolve().is_relative_to(r) for r in roots),'output must be a fresh external file')
    try:
        result=report(*roots);code=int(not result['comparisonsMatched'])
    except (Unsupported,OSError,ValueError,subprocess.SubprocessError,plistlib.InvalidFileException) as e:
        result={'schema':1,'result':'unverified','reason':str(e) if isinstance(e,Unsupported) else type(e).__name__,
                'physicalInstallOrLaunchObserved':False,'revocationAndAppleAuthorizationConfirmed':False};code=2
    with dest.open('x') as f:json.dump(result,f,indent=2);f.write('\n')
    return code
if __name__=='__main__':
    try: sys.exit(main())
    except Unsupported as exc: print('Unverified:',str(exc),file=sys.stderr);sys.exit(2)
