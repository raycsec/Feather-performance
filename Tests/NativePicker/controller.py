"""One simulator qualification of the normal Files picker; the device IPA is read-only input."""
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import stat
import subprocess as sp
import tempfile

SOURCE = '0712d370f740d69ec30161568021c45919ff496d'
PARENT = '5fe923f6ce8def28ceb0b2f940312deace87bf23'
IPA_SHA = '570fdfcb1d43cdd1fb21022a042c156453697df36027226a094e344d217fbb01'
REPORT_SHA = '5ab522d1c4158e51353f733c1822984184682d6dedcc4b2250dca57c08094ce4'
IPA_BYTES = 15105940
DIR = Path(__file__).resolve().parent
CASE = 'Tests/SimulatorUI/FeatherSmoke.swift'
PRESERVED = {'Tests/SimulatorUI/project.py':'ba76cd4d4039763238baa8f0c4b94212e0f5859b4bd1f2aa30234959b351a25d',
    'Tests/SimulatorUI/seed.py':'fb7fe3d59c910c968a6828cc96b3cdda120ff9689f88933efac0edc7a4eefb87',
    'Feather.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved':'f5fef932c544d0d7954dfd7a1287b745cc0ef05399303ff567fcae6a5d95d09f'}
BEFORE_CASE = '7fb4d0fa08397d1a60b2bb6eaded5a98a33735572e68d6a4181df0f3c7fa133b'
DRIVER = {'FeatherSmoke.swift':'1cbc54a5ad0eff308c1df6987ab294e9c273d0cf1c4092d86165884353dc9c26', 'picker-fixtures.py':'210bfdc19acfa39255cd9bbf3a4e648909dcdbb3c78c7ce31074895767ad5b22', 'run-picker.sh':'0fe940262e1735d2820921bfa50cf78a4d66d52c91b4453b422b329f5f46a1ba'}
MODULES = {'IDeviceKitten':'837cf1e14d4875771dd5ee1b754a4c86215c5db3','Zsign':'c4ba9da4283031c07efa03bce42c4b8602d22e73'}
REPO = 'raycsec/Feather-performance'
REF = 'refs/heads/work/performance-background'
MARKER = '[verify-files-picker]'
RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-26-2'
DEVICE = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'
CONTROL_FILES = {'.github/workflows/feather-native-picker.yml', 'Tests/NativePicker/controller.py',
                 *('Tests/NativePicker/'+n for n in DRIVER)}

def check(ok, reason):
    if not ok: raise ValueError(reason)

def output(*cmd):
    return sp.check_output(cmd, text=True).strip()

def regular(p):
    return p.is_file() and not p.is_symlink()

def digest(p):
    check(regular(p), 'expected regular non-symlink file')
    h = hashlib.sha256()
    with p.open('rb') as f:
        for block in iter(lambda:f.read(1<<20), b''): h.update(block)
    return h.hexdigest()

def controls(event, env):
    e = event
    c = env['GITHUB_SHA']
    check(env['GITHUB_REPOSITORY']==e['repository']['full_name']==REPO and e['repository']['visibility']=='public'
          and env['GITHUB_REF']==e['ref']==REF and env['GITHUB_EVENT_NAME']=='push' and env['GITHUB_RUN_ATTEMPT']=='1'
          and e['before']==PARENT and e['forced'] is False and e['deleted'] is False and e['after']==e['head_commit']['id']==c
          and e['head_commit']['message']==MARKER and re.fullmatch(r'[0-9a-f]{40}',c)
          and re.fullmatch(r'[1-9][0-9]*',env['GITHUB_RUN_ID']), 'unapproved trigger')
    git = ['git','-C',str(DIR)]
    check(output(*git, 'rev-parse','HEAD')==c and output(*git,'show','-s','--format=%P',c)==PARENT
          and output(*git,'show','-s','--format=%B',c)==MARKER, 'not the one approved single-parent verification commit')
    paths = sp.check_output(git+['diff','--no-renames','--name-only','-z',PARENT,c,'--']).split(b'\0')
    check({p.decode() for p in paths if p}==CONTROL_FILES, 'trigger changes are not limited to this validation')
    check(not output(*git,'status','--porcelain=v1','-uall') and all(digest(DIR/n)==d for n,d in DRIVER.items()),'unreviewed control input')

def check_source(after):
    check(output('git','rev-parse','HEAD')==SOURCE, 'wrong product commit')
    rows=sp.check_output(['git','status','--porcelain=v1','-z','-uall','--ignore-submodules=dirty'])
    check(rows==(b' M '+CASE.encode()+b'\0' if after else b''), 'product or unrelated test source changed')
    p=Path(CASE)
    check(regular(p) and not p.stat().st_mode & 0o111 and digest(p)==(DRIVER[p.name] if after else BEFORE_CASE),
          'wrong test-only source or mode')
    check(all(digest(Path(n))==d for n,d in PRESERVED.items()), 'frozen build generator, lock or fixture generator changed')

def deps():
    result={}
    for n,rev in MODULES.items():
        check(output('git','-C',n,'rev-parse','HEAD')==rev and
              not sp.check_output(['git','-C',n,'ls-files','--others','--exclude-standard','-z']) and
              not sp.check_output(['git','-C',n,'diff','--cached','--name-only','-z',rev]), 'unpinned local package')
        result[n]=hashlib.sha256(sp.check_output(['git','-C',n,'diff','--no-ext-diff','--no-textconv','--binary',rev])).hexdigest()
    return result

def original(folder):
    ipa=folder/'Feather-unsigned.ipa'; checksum=folder/(ipa.name+'.sha256'); report=folder/'Feather-unsigned.verification.json'
    check(not folder.is_symlink() and set(folder.iterdir())=={ipa,checksum,report} and all(regular(p) for p in (ipa,checksum,report)), 'wrong device artifact members')
    check(ipa.stat().st_size==IPA_BYTES and digest(ipa)==IPA_SHA and checksum.read_text().split()==[IPA_SHA,ipa.name]
          and digest(report)==REPORT_SHA, 'original device bytes/report/checksum mismatch')
    data=json.loads(report.read_bytes())
    check(data['source_commit']==SOURCE and data['sha256']==IPA_SHA and data['signing']=='unsigned'
          and data['profiles']==data['signature_envelopes']==data['load_command_signatures']==0 and
          data['verified_resource_and_section_inventory'] is True, 'original verification did not attest an unsigned IPA')
    return ipa

def intel_slices(spm, *, openssl_revision='623c84da314e85363236507ca38a4bde65df21c3'):
    # Default preserves this controller's historical frozen 0712d37 run. Current gates pass their verified project pin.
    archs={}
    for n,pat in [('IDevice','artifacts/**/IDevice.xcframework/Info.plist'),('OpenSSL','checkouts/*/Frameworks/OpenSSL.xcframework/Info.plist')]:
        found=list(spm.glob(pat))
        check(len(found)==1, 'missing/ambiguous '+n+' manifest')
        f=found[0]
        if n=='OpenSSL':
            check(output('git','-C',f.parents[2],'rev-parse','HEAD')==openssl_revision,'OpenSSL revision mismatch')
        libs=[v for v in plistlib.loads(f.read_bytes())['AvailableLibraries'] if v['SupportedPlatform']=='ios' and v.get('SupportedPlatformVariant')=='simulator']
        check(len(libs)==1,'missing/ambiguous simulator library')
        arm=libs[0]; binary=f.parent/arm['LibraryIdentifier']/arm['BinaryPath']
        check(binary.is_file() and binary.resolve().is_relative_to(f.parent.resolve()),'simulator binary missing or outside selected XCFramework')
        # Query the binary itself. LLVM lipo's -archs accepts exactly one input;
        # comparing the complete list also rejects extra and duplicate slices.
        archs[n]=sorted(output('xcrun','lipo','-archs',binary).split())
        check(archs[n]==['arm64','x86_64'],'unexpected simulator architectures')
    return archs

def picker_claim(p):
    check(regular(p) and p.stat().st_size<=4096, 'missing or unbounded picker report')
    files=[]
    for kind,h,n in [('small','2ca78d8c2a5e5341e1178d20286b9ceb786c72aef8719a6a336a1db8577c2b1a',66699),('frozen',IPA_SHA,IPA_BYTES)]:
        files.append(dict(kind=kind,sha256=h,bytes=n,readOnly=True,receiptMatches=True,
                          sealedManifestMatches=True,libraryRecordMatches=True))
    want=dict(schema=1,gate='nativeFilesPicker',source=SOURCE,method='testNativeFilesPickerImportsBoth',passed=True,files=files)
    # Compare canonical JSON rather than Python bool/int equality, reject extra fields,
    # and return only this locally typed allowlist; never forward arbitrary input/logs.
    check(json.dumps(json.loads(p.read_bytes()),sort_keys=True)==json.dumps(want,sort_keys=True), 'case, source, receipt or readonly evidence mismatch')
    return want

def main():
    env=os.environ
    controls(json.loads(Path(env['GITHUB_EVENT_PATH']).read_bytes()), env)
    check(platform.system()=='Darwin' and env['RUNNER_ARCH']=='X64' and platform.machine()=='x86_64','not native hosted Intel')
    check_source(False)
    check(not output('git','status','--porcelain=v1','-uall','--ignore-submodules=none'),'frozen product or submodule was not clean')
    xcode=output('xcodebuild','-version'); sdk=output('xcrun','--sdk','iphonesimulator','--show-sdk-version')
    check(xcode.splitlines()==['Xcode 26.3','Build version 17C529'] and sdk=='26.2','unexpected Apple SDK or Xcode')
    check(any(x['identifier']==RUNTIME and x.get('isAvailable') is True for x in
        json.loads(output('xcrun','simctl','list','runtimes','--json'))['runtimes']), 'iOS 26.2 runtime unavailable')
    check(any(x['identifier']==DEVICE for x in json.loads(output('xcrun','simctl','list','devicetypes','--json'))['devicetypes']), 'iPhone 17 unavailable')
    temp=Path(env['RUNNER_TEMP']).resolve()
    ipa=original(temp/'frozen-artifact'); ipa.chmod(0o444)  # runner cache only; never touch the remote product
    dest=temp/'picker-verified.json'; check(not os.path.lexists(dest),'unexpected existing output')
    sp.run(['bash','Scripts/prepare-performance.sh'],check=True)
    snapshot=deps()
    with tempfile.TemporaryDirectory(prefix='native-picker-',dir=temp) as d:
        work=Path(d); packages=work/'packages'; evidence=work/'attestation.json'
        sp.run(['xcodebuild','-project','Feather.xcodeproj','-scheme','Feather','-resolvePackageDependencies',
                '-onlyUsePackageVersionsFromResolvedFile','-clonedSourcePackagesDirPath',str(packages)],check=True)
        archs=intel_slices(packages); check_source(False)
        check(deps()==snapshot, 'dependency sources changed while resolving')
        Path(CASE).write_bytes((DIR/Path(CASE).name).read_bytes())
        check_source(True)
        # No absolute path passed to XCTest, no old document-open/handshake/self-install flow.
        try:
            sp.run(['bash',str(DIR/'run-picker.sh')],check=True,env={**env,
                'FEATHER_SIM_SPM':str(packages),'FEATHER_TEST_UNSIGNED_IPA':str(ipa),'FEATHER_PICKER_EVIDENCE':str(evidence)})
            case=picker_claim(evidence)
        finally:
            check_source(True)
            check(deps()==snapshot,'local dependency sources changed during the picker test')
            check(original(ipa.parent)==ipa and stat.S_IMODE(ipa.stat().st_mode)==0o444,'original device input changed')
    report=dict(case=case, tested_product_commit=SOURCE, verification_commit=env['GITHUB_SHA'],
        trigger_parent=PARENT, verification_run=env['GITHUB_RUN_ID'],run_attempt=1,
        runner='macos-26-intel',simulator_arch='x86_64',xcode=xcode,sdk=sdk,runtime=RUNTIME,device_type=DEVICE,
        device_build_run='52827007544',device_artifact_id='18274206600',device_ipa_sha256=IPA_SHA,
        device_artifact_report_sha256=REPORT_SHA,actual_dependency_archs=archs, reviewed_test_sha256=DRIVER,
        replaced_test_source_sha256=BEFORE_CASE,preserved_build_inputs=PRESERVED,local_package_diff_sha256=snapshot,
        scope='One native Files picker test on a disposable simulator. Does not qualify external document-open, full UX, installation, signing or physical-device behavior.')
    with dest.open('x') as f: json.dump(report,f,indent=2,sort_keys=True); f.write('\n')

if __name__=='__main__': main()
