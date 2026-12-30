"""One frozen source, existing unsigned device artifact as DATA, never installed on a device."""
import hashlib
import json
import stat
import os
from pathlib import Path
import platform
import plistlib
import subprocess as sp
import tempfile

SOURCE = '0712d370f740d69ec30161568021c45919ff496d'
DIGEST = '570fdfcb1d43cdd1fb21022a042c156453697df36027226a094e344d217fbb01'
ORIGINAL = '3fefe6c2d69e1b39d063d773c2eb96c74711f49b6dd65dd6b03358c4c8bc81c5'
SSL_REV = '623c84da314e85363236507ca38a4bde65df21c3'
NAMES = ('01-library', '02-unprovisioned-import', '03-export-session', '04-task-history')
PATCH = Path(__file__).resolve().with_name('diagnostic-harness.patch')
PATCH_SHA = 'f19c0b716bed26ee977f5e1dd1febf2f1e1128cf6a22db29f4820d0a2de26648'
# (frozen SHA256 or None for a new file, reviewed postimage SHA256).
APPROVED = {'Tests/SimulatorUI/FeatherSmoke.swift': ('7fb4d0fa08397d1a60b2bb6eaded5a98a33735572e68d6a4181df0f3c7fa133b',
                                          '7003cc853f4b30f29394dc8dbebeb56876163907e9dce13950ce5c0930fa0026'),
 'Tests/SimulatorUI/handshake.py': (None,
                                    '6229b212f08343c78a44739a041a1df156e0e696c08c230f7c0540c613cae52f'),
 'Tests/SimulatorUI/run.sh': ('3fefe6c2d69e1b39d063d773c2eb96c74711f49b6dd65dd6b03358c4c8bc81c5',
                              'e995decde229fb03e238216450321d3c20ee6816a208c4f03cafb4fe09a3c77a'),
 'Tests/SimulatorUI/seed.py': ('fb7fe3d59c910c968a6828cc96b3cdda120ff9689f88933efac0edc7a4eefb87',
                               '293b04dfc25d0c20bc67f098c08c95fbb22d44d77a88eeece02b76ff17ddd6f8'),
 'Tests/SimulatorUI/triage.py': (None,
                                 '274444496e51d48000b376a70326e5f17ebccc9c34f01a46d3916345ba07f579')}
PRESERVED = {
    'Tests/SimulatorUI/collect.py':'ec718399893bd1567535f70a0ee2bea347d839c7f936201082eb3122558d39ac',
    'Tests/SimulatorUI/project.py':'ba76cd4d4039763238baa8f0c4b94212e0f5859b4bd1f2aa30234959b351a25d',
}
def need(ok, message):
    if not ok: raise ValueError(message)
def output(*args): return sp.check_output(args, text=True).strip()
def digest(p):
    with p.open('rb') as f: return hashlib.file_digest(f, 'sha256').hexdigest()
def artifact(folder):
    ipa=folder/'Feather-unsigned.ipa'; checksum=folder/(ipa.name+'.sha256')
    report=folder/'Feather-unsigned.verification.json'
    need(set(folder.iterdir())=={ipa,checksum,report} and all(p.is_file() and not p.is_symlink() for p in (ipa,checksum,report)), 'wrong artifact members')
    need(digest(ipa)==DIGEST and checksum.read_text().strip()==DIGEST+'  '+ipa.name, 'device IPA digest mismatch')
    r=json.loads(report.read_bytes())
    need(r['source_commit']==SOURCE and r['sha256']==DIGEST and r['signing']=='unsigned' and r['ipa_bytes']==ipa.stat().st_size
         and r['signed_entitlements_present'] is False and r['apple_signature_display']=='not signed at all'
         and r['profiles']==r['signature_envelopes']==r['load_command_signatures']==0
         and r['embedded_openssl_arm64'] is True and bool(r['openssl_clients'])
         and r['verified_resource_and_section_inventory'] is True, 'wrong original device verification')
    return ipa

def changed_paths():
    # -z means no filename quoting or line-oriented ambiguity. No staged edit, rename
    # or conflict is permitted. Standard Xcode ignored userdata/build outputs are not sources.
    rows=sp.check_output(['git','status','--porcelain=v1','-z','--untracked-files=all','--ignore-submodules=dirty']).split(b'\0')
    result={}
    for row in filter(None,rows):
        need(row[:3] in (b' M ',b'?? '),'forbidden status in frozen worktree')
        result[row[3:].decode('utf8','strict')]=row[:2].decode()
    return result

def dependency_state():
    # Prepare script verifies its authorized package edits; fingerprint the exact patched
    # source AND reject untracked files. Do not log diff content or paths from the simulator.
    state={}
    for name in ('Zsign','IDeviceKitten'):
        need(not sp.check_output(['git','-C',name,'ls-files','--others','--exclude-standard']),'unexpected source in local package')
        state[name]=(output('git','-C',name,'rev-parse','HEAD'),
            hashlib.sha256(sp.check_output(['git','-C',name,'diff','--no-ext-diff','--binary','HEAD'])).hexdigest())
    return state

def ensure_harness(after):
    expected={n:(' M' if old else '??') for n,(old,new) in APPROVED.items()} if after else {}
    need(changed_paths()==expected,'unapproved tracked/untracked/staged source change')
    for name,(old,new) in APPROVED.items():
        p=Path(name); want=new if after else old
        need(p.parent==Path('Tests/SimulatorUI') and p.resolve().parent==p.parent.resolve(),'outside harness directory')
        if want is None: need(not os.path.lexists(p),'new diagnostic source already exists');continue
        need(not p.is_symlink() and p.is_file() and digest(p)==want,'incorrect reviewed source: '+name)
        if old:
            frozen_mode=output('git','ls-tree',SOURCE,'--',name).split()[0]
            need(frozen_mode in ('100644','100755') and bool(p.stat().st_mode & stat.S_IXUSR)==(frozen_mode=='100755'),'reviewed file mode changed')
        else: need(not p.stat().st_mode & 0o111,'new diagnostic helper unexpectedly executable')
    for name,want in PRESERVED.items():
        p=Path(name);need(not p.is_symlink() and digest(p)==want,'acceptance collector/project changed')

def install_harness():
    ensure_harness(False)
    need(PATCH.is_file() and not PATCH.is_symlink() and digest(PATCH)==PATCH_SHA,'wrong diagnostic harness patch')
    rows=sp.check_output(['git','apply','--numstat','-z',PATCH]).split(b'\0')
    paths=[r.split(b'\t',2)[2].decode() for r in rows if r]
    need(len(paths)==len(set(paths)) and set(paths)==set(APPROVED),'patch paths differ from reviewed paths')
    sp.run(['git','apply','--check',PATCH],check=True)
    sp.run(['git','apply',PATCH],check=True)
    ensure_harness(True)
    print('Only the reviewed diagnostic harness is changed:',PATCH_SHA,flush=True)

def adapt(original):
    before=b'[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]]\n'
    after=before.replace(b'arm64',b'x86_64')
    need(hashlib.sha256(original).hexdigest()==APPROVED['Tests/SimulatorUI/run.sh'][1] and original.count(before)==1, 'unrecognized frozen driver')
    return original.replace(before,after,1)

def slices(spm):
    arches={}
    for label,glob in (('OpenSSL','checkouts/*/Frameworks/OpenSSL.xcframework/Info.plist'),
                       ('IDevice','artifacts/**/IDevice.xcframework/Info.plist')):
        candidates=list(spm.glob(glob))
        need(len(candidates)==1,'missing/ambiguous '+label+' XCFramework')
        manifest=candidates[0]
        if label=='OpenSSL':
            need(output('git','-C',manifest.parents[2],'rev-parse','HEAD')==SSL_REV,'unpinned OpenSSL revision')
        options=[i for i in plistlib.loads(manifest.read_bytes())['AvailableLibraries']
                 if i['SupportedPlatform']=='ios' and i.get('SupportedPlatformVariant')=='simulator']
        need(len(options)==1,'missing/ambiguous simulator variant')
        item=options[0]; path=manifest.parent/item['LibraryIdentifier']/item['BinaryPath']
        need(path.is_file() and path.resolve().is_relative_to(manifest.parent.resolve()),'bad binary path')
        sp.run(['xcrun','lipo',path,'-verify_arch','x86_64','arm64'],check=True)
        arches[label]=output('xcrun','lipo',path,'-archs').split()
        need(set(arches[label])=={'arm64','x86_64'},'unexpected actual '+label+' slices')
    return arches

def main():
    need(os.environ['RUNNER_ARCH']=='X64' and platform.system()=='Darwin' and platform.machine()=='x86_64','not native hosted Intel')
    need(output('git','rev-parse','HEAD')==SOURCE and not output('git','status','--porcelain'),'not a clean frozen checkout')
    xcode=output('xcodebuild','-version'); sdk=output('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    need(xcode.splitlines()==['Xcode 26.3','Build version 17C529'] and sdk=='26.2','wrong Apple tools')
    rt='com.apple.CoreSimulator.SimRuntime.iOS-26-2'; dt='com.apple.CoreSimulator.SimDeviceType.iPhone-17'
    need(any(r['identifier']==rt and r.get('isAvailable') is True for r in json.loads(output('xcrun','simctl','list','runtimes','--json'))['runtimes']), 'iOS 26.2 runtime unavailable on Intel')
    need(any(d['identifier']==dt for d in json.loads(output('xcrun','simctl','list','devicetypes','--json'))['devicetypes']), 'iPhone 17 simulator not available')
    temp=Path(os.environ['RUNNER_TEMP']).resolve(); ipa=artifact(temp/'frozen-artifact')
    driver=Path('Tests/SimulatorUI/run.sh').resolve()
    sp.run(['bash','Scripts/prepare-performance.sh'],check=True)  # same frozen, pinned device-build adapters
    spm=temp/'intel-spm'; result=temp/'FrozenIntel.xcresult'; evidence=temp/'verified-intel'
    sp.run(['xcodebuild','-project','Feather.xcodeproj','-scheme','Feather','-resolvePackageDependencies',
            '-onlyUsePackageVersionsFromResolvedFile','-clonedSourcePackagesDirPath',spm],check=True)
    verified=slices(spm)
    dep_state=dependency_state(); install_harness(); changed=adapt(driver.read_bytes())
    try:
        with tempfile.TemporaryDirectory(dir=temp) as work:
            copy=Path(work)/'intel-only.sh'; copy.write_bytes(changed)
            # The frozen driver uses dirname "$0". Preserve it without modifying files in the checkout.
            sp.run(['/bin/bash','-c','source "$1"',driver,copy],check=True,env={
                **os.environ,'FEATHER_SIM_RESULT':str(result),'FEATHER_SIM_SPM':str(spm),
                'FEATHER_TEST_UNSIGNED_IPA':str(ipa),'FEATHER_TEST_UNSIGNED_SHA256':DIGEST})
        sp.run(['python3','-B','Tests/SimulatorUI/collect.py',result,evidence],check=True)
    finally:
        ensure_harness(True)
        need(dependency_state()==dep_state,'frozen local package source changed during test')
    need(set(p.name for p in evidence.iterdir())=={n+'.png' for n in NAMES},'unexpected published attachments')
    report=dict(device_source=SOURCE, device_run='52827007544', device_artifact_id='18274206600', device_ipa_sha256=DIGEST,
        verification_commit=os.environ['GITHUB_SHA'], verification_run=os.environ['GITHUB_RUN_ID'],
        runner='macos-26-intel', simulator_arch=platform.machine(), xcode=xcode, simulator_sdk=sdk, runtime=rt, device_type=dt,
        frozen_driver_sha256=ORIGINAL, private_helper_sha256=hashlib.sha256(changed).hexdigest(),
        harness_change='Diagnostic launch-time test fixture delivery and independent case outcomes; Intel host guard. App and acceptance collector unchanged.',
        diagnostic_patch_sha256=PATCH_SHA, harness_file_sha256={n:{'before':a,'after':b} for n,(a,b) in APPROVED.items()},
        unchanged_acceptance_files=PRESERVED, actual_dependency_archs=verified,
        passed_tests=['testRealLibraryDocumentExportAndHistory','testFrozenDevicePackageInChinese'],
        screenshots_sha256={n:digest(evidence/(n+'.png')) for n in NAMES},
        scope='Simulator UI; device IPA used only as input data. No new device build, signing identity, or device installation.')
    (evidence/'verification.json').write_text(json.dumps(report,indent=2,sort_keys=True)+'\n')
if __name__=='__main__': main()
