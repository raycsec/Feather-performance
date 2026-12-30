"""One frozen source, existing unsigned device artifact as DATA, never installed on a device."""
import hashlib
import json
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

def adapt(original):
    before=b'[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]]\n'
    after=before.replace(b'arm64',b'x86_64')
    need(hashlib.sha256(original).hexdigest()==ORIGINAL and original.count(before)==1, 'unrecognized frozen driver')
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
    driver=Path('Tests/SimulatorUI/run.sh').resolve(); changed=adapt(driver.read_bytes())
    sp.run(['bash','Scripts/prepare-performance.sh'],check=True)  # same frozen, pinned device-build adapters
    spm=temp/'intel-spm'; result=temp/'FrozenIntel.xcresult'; evidence=temp/'verified-intel'
    sp.run(['xcodebuild','-project','Feather.xcodeproj','-scheme','Feather','-resolvePackageDependencies',
            '-onlyUsePackageVersionsFromResolvedFile','-clonedSourcePackagesDirPath',spm],check=True)
    verified=slices(spm)
    with tempfile.TemporaryDirectory(dir=temp) as work:
        copy=Path(work)/'intel-only.sh'; copy.write_bytes(changed)
        # The frozen driver uses dirname "$0". Preserve it without modifying files in the checkout.
        sp.run(['/bin/bash','-c','source "$1"',driver,copy],check=True,env={
            **os.environ,'FEATHER_SIM_RESULT':str(result),'FEATHER_SIM_SPM':str(spm),
            'FEATHER_TEST_UNSIGNED_IPA':str(ipa),'FEATHER_TEST_UNSIGNED_SHA256':DIGEST})
    sp.run(['python3','-B','Tests/SimulatorUI/collect.py',result,evidence],check=True)
    need(set(p.name for p in evidence.iterdir())=={n+'.png' for n in NAMES},'unexpected published attachments')
    need(not output('git','status','--porcelain','--untracked-files=all','--ignore-submodules=dirty'),'frozen tracked/untracked source changed')
    report=dict(device_source=SOURCE, device_run='52827007544', device_artifact_id='18274206600', device_ipa_sha256=DIGEST,
        verification_commit=os.environ['GITHUB_SHA'], verification_run=os.environ['GITHUB_RUN_ID'],
        runner='macos-26-intel', simulator_arch=platform.machine(), xcode=xcode, simulator_sdk=sdk, runtime=rt, device_type=dt,
        frozen_driver_sha256=ORIGINAL, private_helper_sha256=hashlib.sha256(changed).hexdigest(),
        harness_change='Darwin host architecture guard only: arm64 -> x86_64', actual_dependency_archs=verified,
        passed_tests=['testRealLibraryDocumentExportAndHistory','testFrozenDevicePackageInChinese'],
        screenshots_sha256={n:digest(evidence/(n+'.png')) for n in NAMES},
        scope='Simulator UI; device IPA used only as input data. No new device build, signing identity, or device installation.')
    (evidence/'verification.json').write_text(json.dumps(report,indent=2,sort_keys=True)+'\n')
if __name__=='__main__': main()
