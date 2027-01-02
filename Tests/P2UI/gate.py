"""Same-run provenance, disposable UITest project and independent post-run checks."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess as sp
import sys
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
METHOD = 'testReleaseStorageAttributionAndPicker'
HOST = 'com.raysec.feather'


def module(name, rel):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'Tests' / rel)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


native = module('native_receipts', 'NativePicker/picker-fixtures.py')
controller = module('native_slices', 'NativePicker/controller.py')
seed = module('synthetic_document', 'SimulatorUI/seed.py')
SMALL = native.CASES[0]


def need(value, reason):
    if not value:
        raise ValueError(reason)


def input_artifact(folder, sha):
    ipa = folder / 'Feather-unsigned.ipa'
    checksum = folder / (ipa.name + '.sha256')
    report = folder / 'Feather-unsigned.verification.json'
    need(not folder.is_symlink() and set(folder.iterdir()) == {ipa, checksum, report}
         and all(not p.is_symlink() and p.is_file() for p in (ipa, checksum, report)), 'unexpected device artifact members')
    digest = native.digest(ipa, 512 << 20)
    need(0 < checksum.stat().st_size < 256 and checksum.read_text().split() == [digest, ipa.name], 'device checksum mismatch')
    need(0 < report.stat().st_size <= 1 << 20, 'unexpected device report size')
    data = json.loads(report.read_bytes())
    need(re.fullmatch('[0-9a-f]{40}', sha) and data['source_commit'] == sha and data['sha256'] == digest
         and data['ipa_bytes'] == ipa.stat().st_size and data['signing'] == 'unsigned' and data['host'] == HOST
         and data['widget'] == HOST + '.activity' and data['signed_entitlements_present'] is False
         and data['apple_signature_display'] == 'not signed at all' and data['verified_resource_and_section_inventory'] is True
         and all(type(data[k]) is int and data[k] == 0 for k in ('profiles', 'signature_envelopes', 'load_command_signatures')),
         'same-revision unsigned archive not attested')
    return dict(sha256=digest, bytes=data['ipa_bytes'], unsignedReportSHA256=hashlib.sha256(report.read_bytes()).hexdigest())


def ci_input():
    sha = os.environ['GITHUB_SHA']
    need(controller.output('git', 'rev-parse', 'HEAD') == sha, 'checkout SHA mismatch')
    return input_artifact(Path(os.environ['RUNNER_TEMP']) / 'tested-product', sha)


def project(target):
    # The original generator supplies both Debug and Release build configurations.
    # Retarget ONLY its throwaway PBXFileReference and scheme TestAction, never
    # overwrite the frozen tests, project, dependency graph or shipping target.
    sp.run([sys.executable, '-B', ROOT / 'Tests/SimulatorUI/project.py', target], check=True)
    pbx = target / 'project.pbxproj'
    data = plistlib.loads(pbx.read_bytes())
    refs = [r for r in data['objects'].values() if r.get('isa') == 'PBXFileReference'
            and r.get('path') == 'Tests/SimulatorUI/FeatherSmoke.swift']
    need(len(refs) == 1 and refs[0]['sourceTree'] == 'SOURCE_ROOT', 'unexpected UI source reference')
    merged = target / 'P2Case.swift'
    with merged.open('xb') as f:
        f.write((ROOT / 'Tests/NativePicker/FeatherSmoke.swift').read_bytes())
        f.write(b'\n' + (HERE / 'P2Case.swift').read_bytes())
        f.write(b'\n' + (ROOT / 'Tests/PackageURLImport/ReleaseCase.swift').read_bytes())
        f.write(b'\n' + (ROOT / 'Tests/LocalFilesHandoff/PickerCase.swift').read_bytes())
    refs[0]['path'] = str(merged.relative_to(ROOT))
    pbx.write_bytes(plistlib.dumps(data))
    path = target / 'xcshareddata/xcschemes/FeatherSmoke.xcscheme'
    scheme = ET.parse(path)
    act = scheme.getroot().findall('TestAction')
    need(len(act) == 1 and act[0].get('buildConfiguration') == 'Debug', 'unexpected UI scheme')
    act[0].set('buildConfiguration', 'Release')
    scheme.write(path, encoding='utf-8', xml_declaration=True)


def prepare(root):
    doc = native.safe(root, root / 'Documents')
    out = doc / 'Feather-QA'
    out.mkdir(mode=0o700)
    archive = out / SMALL[1]
    seed.fixture(archive, ['CI Local Fixture'])
    native.attest(archive, SMALL)
    need(seed.read_contract(archive)[:2] == ('CI Local Fixture', SMALL[2]), 'wrong fixture')
    out.chmod(0o555)


def result(summary, tests):
    def cases(nodes):
        for n in nodes:
            if n.get('nodeType') == 'Test Case':
                yield n.get('nodeIdentifier') or n['name'], str(n.get('result')).lower()
            else:
                yield from cases(n.get('children', []))
    rows = list(cases(tests['testNodes']))
    need(summary['passedTests'] == 1 and summary['failedTests'] == 0 and summary['skippedTests'] == 0
         and len(rows) == 1 and rows[0][1] == 'passed'
         and re.fullmatch(r'(?:FeatherSmoke[ ./])*' + METHOD + r'(?:\(\))?', rows[0][0]), 'wrong XCResult test/counts')


def verify(device, path, xcresult, archfile, dest):
    root = native.checked(path, device)
    fact = native.record(root, SMALL)  # source hash/mode, checksum, sealed generation ID + DB row
    def xc(which):
        return json.loads(sp.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', which, '--path', xcresult], timeout=60))
    result(xc('summary'), xc('tests'))
    evidence = dict(schema=1, source=os.environ['GITHUB_SHA'], run=os.environ['GITHUB_RUN_ID'], attempt=os.environ['GITHUB_RUN_ATTEMPT'],
                    host='macos-26-intel', simulator='iPhone 17 / iOS 26.2 / x86_64', configuration='Release', method=METHOD,
                    file=fact, deviceArtifact=ci_input(), dependencySlices=json.loads(archfile.read_text()),
                    observations=['eightSourcesTabVisitsAcrossRelaunchWithoutBlockingPrompt', 'settingsMeasuredAllocation', 'neutralUpstreamStaticAuthorsAndOfflineLicenseWithoutRetiredActions', 'nativeFilesSelection',
                                  'restartedSingleRowWithSignAndInfoNoInstall'],
                    scope='Simulator only; device IPA provenance checked, not run/imported. No physical-device, signing, installation, network or broader-suite claim.')
    with dest.open('x') as f:
        json.dump(evidence, f, sort_keys=True, indent=2)
        f.write('\n')



# Only fixed markers; paths, raw logs, raw XCResults and app data are never included.
def failure_observation(markers, audit):
    routes=set("storage attribution picker sourcesFirstFour sourcesAfterRestart reopenedActionsObserved reopened".split())
    failures=set("controlUnreachable exactFilenameUnavailable featherLocationUnavailable importFromFilesUnavailable importMenuUnavailable launchUnavailable libraryRootUnavailable libraryRowMissing libraryUnavailable notFresh obsoleteSettingsAction offlineLicenseUnavailable onMyIPhoneUnavailable pickerDidNotDeliver pickerNotPresented promotionVisible qaFolderUnavailable reopenedActionsUnavailable rowNotPersistent settingsTabUnavailable signActionUnavailable sourcesDidNotRemainInteractive sourcesRootUnavailable sourcesTabUnavailable sourcesUnexpectedAlert staticAttributionMissing storageBackUnavailable storageScanUnavailable storageValueUnavailable unexpectedInstallAction upstreamNotIdentified wrongFinalRows wrongReopenedRow unclassified preflightRejected.notReadable preflightRejected.damaged preflightRejected.notAppArchive preflightRejected.ambiguous preflightRejected.limited preflightRejected.unknown preflightRejected.other".split())
    audit_reasons=set("unexpectedSymlink notBoundedRegular sourceMismatch sourceUnavailable receiptUnavailable receiptMismatch invalidSeal receiptChecksum manifestMismatch manifestVersionMismatch libraryIndexUnavailable libraryRecordMismatch wrongSimulator".split())
    result={'outcome':'failed','uiRoutes':[],'failureLabels':[],'importAudit':'unavailable'}
    for line in markers.splitlines():
        prefix,_,value=line.partition(' ')
        if prefix=='P2_ROUTE' and value in routes:result['uiRoutes'].append(value)
        if prefix=='P2_UI_FAILURE' and value in failures:result['failureLabels'].append(value)
    for line in audit.splitlines():
        if line == 'P2_UI_AUDIT source, receipt, generation and row matched; XCTest still failed':
            result['importAudit']='sourceReceiptGenerationAndRowMatchButUIFailed'
        elif line.startswith('P2_UI_AUDIT failed: ') and line[20:] in audit_reasons:
            result['importAudit']=line[20:]
    # Bounded even if the runner emitted duplicate breadcrumbs.
    result['uiRoutes']=result['uiRoutes'][-32:]
    result['failureLabels']=result['failureLabels'][-8:]
    return result

def failure_report(work,dest):
    def read(file):
        p=work/file
        return p.read_text() if p.is_file() and not p.is_symlink() and p.stat().st_size<=65536 else ''
    result=failure_observation(read('markers'),read('audit'))
    result.update(schema=1,source=os.environ['GITHUB_SHA'],run=os.environ['GITHUB_RUN_ID'],method=METHOD,physicalDevice=False)
    with dest.open('x') as f:json.dump(result,f,sort_keys=True,indent=2);f.write('\n')


def main():
    op, *args = sys.argv[1:]
    if op == 'input':
        ci_input()
    elif op == 'project':
        project(Path(args[0]))
    elif op == 'slices':
        with Path(args[1]).open('x') as f:
            pins = module('current_probe_pins', 'SimulatorProbeInputs/prepare.py')
            pins.lockpins(ROOT)
            json.dump(controller.intel_slices(Path(args[0]), openssl_revision=pins.REV), f)
    elif op == 'seed':
        prepare(native.checked(Path(args[1]), args[0]))
    elif op == 'inspect':
        root = native.checked(Path(args[1]), args[0])
        try:
            native.record(root, SMALL)
        except native.Stop as exc:
            raise SystemExit('P2_UI_AUDIT failed: ' + str(exc))
        except (OSError, ValueError, KeyError):
            raise SystemExit('P2_UI_AUDIT source, receipt or generation unavailable')
        print('P2_UI_AUDIT source, receipt, generation and row matched; XCTest still failed')
    elif op == 'failure-report':
        failure_report(*map(Path,args))
    elif op == 'verify':
        verify(args[0], *map(Path, args[1:]))
    else:
        raise ValueError('unknown gate operation')


if __name__ == '__main__':
    main()
