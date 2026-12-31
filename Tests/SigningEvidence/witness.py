#!/usr/bin/env python3
"""Read this fork's own previously verified unsigned IPA. Never request or modify an identity/profile."""
import argparse
import hashlib
import io
import json
import os
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'Tests/Integration'))
from macho import inspect
from unsigned import apple_reports_unsigned
from verify_ipa import HOST, WIDGET, verify, require


def check_apple_control(tmp):
    # Local host executable built here; no keychain search, developer identity, provisioning or iOS deployment.
    source, control = tmp/'control.c', tmp/'host-control'
    source.write_text('int main(void) { return 0; }\n')
    subprocess.run(['xcrun','--sdk','macosx','clang',str(source),'-o',str(control)],check=True)
    subprocess.run(['/usr/bin/codesign','--force','--sign','-','--timestamp=none',
                    '--identifier','org.example.fixture-control',str(control)],check=True)
    subprocess.run(['/usr/bin/codesign','--verify','--strict',str(control)],check=True)
    result=subprocess.run(['/usr/bin/codesign','--display','-vvv',str(control)],capture_output=True,
                          text=True,check=True,env={**os.environ,'LANG':'C','LC_ALL':'C'})
    require('Signature=adhoc' in result.stderr,'not the expected local ad-hoc-only control')
    try: apple_reports_unsigned(control)
    except ValueError: pass
    else: raise ValueError('unexpected unsigned verdict for signed host-only control')


def witness(ipa,proof,commit,tmp,apple=False):
    manifest=json.loads(proof.read_bytes())
    require(re.fullmatch('[0-9a-f]{40}',commit) and manifest['source_commit']==commit,'wrong source commit')
    require(ipa.stat().st_size==manifest['ipa_bytes'] and ipa.stat().st_size<=128*1024**2,'unexpected build size')
    with ipa.open('rb') as f: digest=hashlib.file_digest(f,'sha256').hexdigest()
    require(digest==manifest['sha256'] and manifest['signing']=='unsigned' and manifest['host']=='com.raysec.feather',
            'unexpected archive/provenance')
    with zipfile.ZipFile(ipa) as z:
        rows=z.infolist()
        require(len(rows)<=4096 and sum(i.file_size for i in rows)<=384*1024**2 and
                all(i.file_size<=96*1024**2 for i in rows),'unexpected release inventory sizes')
    layout=verify(ipa,unsigned=True)  # Full ZIP CRC, absence of profiles/envelopes, correct iOS release layout.
    require(layout['host']=='com.raysec.feather' and layout['widget']=='com.raysec.feather.activity','unexpected targets')
    members={HOST+'/Feather',WIDGET+'/FeatherActivity',HOST+'/Frameworks/OpenSSL.framework/OpenSSL'}
    require(set(layout['images'])==members,'updated image inventory requires a new review')
    if apple: require(sys.platform=='darwin','--apple requires real Apple host tools')
    with zipfile.ZipFile(ipa) as z:
        # Copy only fixed trusted target executables and plists to a private temp dir for production inspection.
        images=[]
        for name in sorted(members):
            raw=z.read(name)
            slices=inspect(io.BytesIO(raw),len(raw),sections=True)
            require(len(slices)==1 and slices[0]['cpu']==0x100000c and slices[0]['section_count']>0
                    and not slices[0]['has_lc_code_signature'],'not the expected original unsigned arm64 image')
            executable=name.rsplit('/',1)[-1]
            require(slices[0]['filetype']==(6 if executable=='OpenSSL' else 2),'wrong Mach-O file type')
            target=tmp/name; target.parent.mkdir(parents=True,exist_ok=True); target.write_bytes(raw)
            if apple:
                subprocess.run(['xcrun','lipo',str(target),'-verify_arch','arm64'],check=True)
                apple_reports_unsigned(target)
            images.append({'executable':executable,'bytes':len(raw),'arm64':True,'definedSections':slices[0]['section_count'],
                           'sectionSHA256':slices[0]['section_sha256'],'hasOriginalSignatureCommand':False})
        for parent in [HOST,WIDGET]:
            name=parent+'/Info.plist'; target=tmp/name
            target.write_bytes(z.read(name))
            if apple: subprocess.run(['/usr/bin/plutil','-lint',str(target)],check=True)
        host=plistlib.loads(z.read(HOST+'/Info.plist')); widget=plistlib.loads(z.read(WIDGET+'/Info.plist'))
        rows=len(z.infolist())
    subprocess.run(['bash',str(ROOT/'Tests/SigningEvidence/build-review.sh'),str(tmp)],check=True)
    checks=json.loads(subprocess.check_output([str(tmp/'review'),str(tmp/HOST)],text=True))
    if apple: check_apple_control(tmp)
    return {'source':commit,'sha256':digest,'archiveBytes':ipa.stat().st_size,'zipCRCVerifiedEntries':rows,
            'targets':[host['CFBundleIdentifier'],widget['CFBundleIdentifier']],
            'version':layout['version'],'originalImages':images,'declaredLocalLiveActivities':host['NSSupportsLiveActivities'],
            'extensionPoint':widget['NSExtension']['NSExtensionPointIdentifier'],
            'declaredBackgroundModes':host.get('UIBackgroundModes',[]),'profileCount':0,
            'productionReviewWithIllustrativeMetadata':checks,'missingIdentityBlocksAllCases':True,
            'appleToolsOnThisInvocation':apple,'signedHostOnlyControl':apple,'ownerIdentityExamined':False,
            'sourceWasResigned':False,'authorizationAndDeviceInstallVerified':False}


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('ipa',type=pathlib.Path)
    p.add_argument('--manifest',type=pathlib.Path,required=True,help='Same-run unsigned build manifest from this fork')
    p.add_argument('--source',required=True,help='Known exact official build commit, not the current checker')
    p.add_argument('--apple',action='store_true')
    p.add_argument('--output',type=pathlib.Path,required=True)
    a=p.parse_args()
    if a.output.exists(): p.error('Choose a fresh report path; no overwrite.')
    with tempfile.TemporaryDirectory(prefix='feather-sign-proof-') as tmp:
        result=witness(a.ipa,a.manifest,a.source,pathlib.Path(tmp),a.apple)
    with a.output.open('x') as out: json.dump(result,out,indent=2,sort_keys=True);out.write('\n')
    print('Observed two original targets; unsigned and review semantics only; no installation/trust test.')


if __name__=='__main__': main()
