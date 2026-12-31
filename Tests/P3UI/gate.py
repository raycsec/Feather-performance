"""P3-only host observations; nothing in this module is shipped or passed to the AUT."""
from contextlib import closing
import ctypes as C
import errno
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import sqlite3
import stat
import subprocess as sp
import sys
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    obj = importlib.util.module_from_spec(spec); spec.loader.exec_module(obj)
    return obj
p2 = load('p2', ROOT / 'Tests/P2UI/gate.py')
sys.path.insert(0, str(ROOT/'Tests/Snapshots'))
import test_snapshots as snap
from test_import_sink import Sink, ENTRY, BYTES, END
need = p2.need
SHELF = 'org.example.feather.ui.shelf'
CASES = [('P3 Once', 'Once Probe', 'org.example.feather.directory.once'), ('P3 Keep', 'Keep Probe', 'org.example.feather.directory.keep')]
METHOD = 'testP3DirectoryPreflightAndPersistentImport'
# An ordinary visible sibling, not a second app or part of the capture input.
LANDMARKS = {'P3 Once':'Once Location 4C71', 'P3 Keep':'Keep Location 8E52'}


def path_guard(p):
    need(not p.is_symlink() and p.is_dir(), 'directory unavailable')
    return p


def plist(dst, name, exe, bid, typ='APPL', **extra):
    data = dict(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=exe, CFBundleIdentifier=bid,
                CFBundleVersion='1', CFBundleShortVersionString='1.0', CFBundlePackageType=typ,
                CFBundleInfoDictionaryVersion='6.0', MinimumOSVersion='16.0', **extra)
    with (dst/'Info.plist').open('xb') as f: plistlib.dump(data, f)


def compile_probes(work):
    # Original UIKit shell and one original nested dylib; no preinstalled apps, borrowed
    # interfaces, trust data, certs or network. Device binaries are never launched.
    def cc(sdk, target, *args):
        sdkroot = sp.check_output(['xcrun','--sdk',sdk,'--show-sdk-path'], text=True).strip()
        sp.run(['xcrun','--sdk',sdk,'clang','-target',target,'-isysroot',sdkroot,'-O2',*args], check=True)
    shelf = work/'Shelf.app'; shelf.mkdir()
    appflags = ['-fobjc-arc', '-framework', 'UIKit', '-framework', 'Foundation', HERE/'probe.m']
    cc('iphonesimulator','x86_64-apple-ios16.0-simulator', *appflags, '-o', shelf/'Shelf')
    plist(shelf, 'Feather Test Shelf', 'Shelf', SHELF, CFBundleSupportedPlatforms=['iPhoneSimulator'], LSRequiresIPhoneOS=True,
          UIDeviceFamily=[1,2], UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True, UISupportsDocumentBrowser=True, UILaunchScreen={})
    sp.run(['codesign','--force','--sign','-',shelf], check=True)
    cc('iphoneos','arm64-apple-ios16.0', *appflags, '-o', work/'Probe')
    source = work/'nested.c'; source.write_text('int FeatherDirectoryTestValue(void) { return 731; }\n')
    cc('iphoneos','arm64-apple-ios16.0','-dynamiclib','-install_name','@rpath/QAProbe.framework/QAProbe',source,'-o',work/'QAProbe')
    for p, arch in [(shelf/'Shelf','x86_64'), (work/'Probe','arm64'), (work/'QAProbe','arm64')]:
        sp.run(['xcrun','lipo',p,'-verify_arch',arch], check=True)


def seed(root, work):
    doc = path_guard(p2.native.safe(root, root/'Documents'))
    for parent, name, bid in CASES:
        folder = doc/parent; folder.mkdir()
        (folder/LANDMARKS[parent]).mkdir()
        a = folder/(name+'.app'); a.mkdir()
        plist(a, name, 'Probe', bid, CFBundleSupportedPlatforms=['iPhoneOS'], LSRequiresIPhoneOS=True,
              UIDeviceFamily=[1,2], UILaunchScreen={})
        f = a/'Frameworks/QAProbe.framework'; f.mkdir(parents=True)
        plist(f, 'QAProbe', 'QAProbe', bid+'.framework', 'FMWK', CFBundleSupportedPlatforms=['iPhoneOS'])
        for dest in (a/'Probe', f/'QAProbe'):
            with dest.open('xb') as out: out.write((work/dest.name).read_bytes())
            dest.chmod(0o555)
        (a/'Origin.txt').write_text('Only this synthetic directory: ' + bid + '\n')
        for p in [*folder.rglob('*'), folder]:
            p.chmod(0o555 if p.is_dir() or p.name in ('Probe','QAProbe') else 0o444)


def inventory(folder):
    # Refuse unknown symlinks/special files rather than following a new entry.
    inv = {}
    def visit(p):
        s = p.lstat()
        need(not s.st_mode & 0o222 and (stat.S_ISDIR(s.st_mode) or stat.S_ISREG(s.st_mode)), 'changed type or write bits')
        need(len(inv) < 64, 'unexpected source inventory')
        data = dict(mode=s.st_mode, mtime=s.st_mtime_ns)
        inv[str(p.relative_to(folder))] = data
        if stat.S_ISDIR(s.st_mode):
            for child in sorted(p.iterdir()): visit(child)
        else:
            need(s.st_nlink == 1 and s.st_size < 8<<20, 'not a bounded independent file')
            data.update(bytes=s.st_size, sha256=hashlib.sha256(p.read_bytes()).hexdigest())
    visit(folder)
    return inv


def baseline(root):
    doc = p2.native.safe(root,root/'Documents')
    measured = {}
    for parent,name,bid in CASES:
        base=path_guard(doc/parent)
        need({p.name for p in base.iterdir()}=={name+'.app',LANDMARKS[parent]}, 'wrong directory fixture children')
        measured[parent]=inventory(base)  # rejects symlinks before any descendant-file read
        landmark=path_guard(base/LANDMARKS[parent])
        need(not any(landmark.iterdir()),'nonempty fixture landmark')
        info=base/(name+'.app')/'Info.plist'
        need(info.is_file() and 0<info.stat().st_size<=65536 and
             plistlib.loads(info.read_bytes()).get('CFBundleIdentifier')==bid, 'wrong directory fixture identifier')
    return measured


def audit_rows(aut):
    s = aut/'Library/Application Support'
    db = p2.native.safe(aut,s/'Feather.sqlite')
    need(db.is_file(), 'real library DB missing')
    for suffix in ('-wal','-shm'): p2.native.safe(aut,s/('Feather.sqlite'+suffix))
    with closing(sqlite3.connect(db.as_uri()+'?mode=ro', uri=True, timeout=5)) as cn:
        cn.execute('PRAGMA query_only=ON')
        rows=cn.execute('SELECT ZUUID,ZIDENTIFIER,ZNAME FROM ZIMPORTED LIMIT 2').fetchall()
        need(len(rows)==1 and rows[0][1:]==(CASES[1][2],CASES[1][1]), 'expected only the persistent probe, never the once probe')
        need(cn.execute('SELECT count(*) FROM ZSIGNED').fetchone()==(0,), 'unexpected signed row')
    v = str(uuid.UUID(rows[0][0]))
    store = path_guard(p2.native.safe(aut,s/'FeatherBundleSnapshots-v1'))
    need([p.name for p in store.iterdir() if re.fullmatch('[a-fA-F0-9-]{36}',p.name)]==[v], 'unexpected committed generation(s)')
    return store,v


def inspect_receipts(aut,expected):
    f=p2.native.safe(aut,aut/'Library/Application Support/FeatherOperations/jobs-v1.json')
    need(f.is_file() and f.stat().st_size < 1<<20,'missing bounded operations journal')
    rec=json.loads(f.read_bytes())['jobs']
    scans=[r for r in rec if r.get('presentationPurpose')=='folderInspection']
    need(len(scans)>=3 and all(r.get('kind')=='importApp' and r.get('status')=='succeeded'
        and r.get('stage')=='Inspecting app folder' and r.get('unit')=='items' and r.get('total') is None
        and r.get('current') in expected and r.get('title')=='' for r in scans),'missing exact, non-publishing directory inspection counters')
    return len(scans)

def readback_and_compare(store, version, original, work):
    """Hash every actual streamed file, including the nested dylib, without materializing another .app."""
    lib=snap.build(work/'reader.so')
    expected={bytes(original.name + ('' if n=='.' else '/'+n),'utf-8'): v for n,v in inventory(original).items()}
    visited=set(); active=[]  # only one digest context; no collected payload
    def entry(_,path,kind,mode,mtime,size,link):
        if active or path not in expected or path in visited or link: return errno.EBADMSG
        e=expected[path]
        if (mode,mtime,size)!=(stat.S_IMODE(e['mode']),e['mtime']//1_000_000_000,e.get('bytes',0)): return errno.EBADMSG
        if kind!=(ord('F') if 'bytes' in e else ord('D')): return errno.EBADMSG
        visited.add(path)
        if kind==ord('F'):active.append((hashlib.sha256(),e['sha256']))
        return 0
    def consume(_,ptr,n):
        if not active or not ptr or n>snap.BLOCK: return errno.EBADMSG
        active[0][0].update(C.string_at(ptr,n)); return 0
    def end(_):
        if not active:return errno.EBADMSG
        digest,want=active.pop()
        return 0 if digest.hexdigest()==want else errno.EBADMSG
    sink=Sink(ENTRY(entry),BYTES(consume),END(end))
    lib.fs_snapshot_stream.argtypes=[C.c_char_p,C.c_char_p,C.POINTER(Sink),snap.P,snap.P,snap.P,C.POINTER(snap.Stats)]
    stats=snap.Stats()
    rc=lib.fs_snapshot_stream(os.fsencode(store),version.encode(),C.byref(sink),None,None,None,C.byref(stats))
    if rc:raise OSError(rc,os.strerror(rc))
    need(not active and visited==set(expected) and stats.entries==len(expected) and
         re.fullmatch(b'[0-9a-f]{64}',stats.seal),'incomplete verified stream')
    return dict(manifestSHA256=stats.seal.decode(),logicalBytes=stats.logical_bytes,entries=stats.entries)


def test_result(summary, tests):
    def walk(nodes):
        for n in nodes:
            if n.get('nodeType')=='Test Case': yield (n.get('nodeIdentifier') or n['name'], n['result'])
            else: yield from walk(n.get('children',[]))
    rows=list(walk(tests['testNodes']))
    need((summary['passedTests'],summary['failedTests'],summary['skippedTests'])==(1,0,0) and len(rows)==1 and
        rows[0][1].lower()=='passed' and re.fullmatch(r'(?:FeatherSmoke[ ./])*'+METHOD+r'(?:\(\))?',rows[0][0]), 'wrong P3 XCTest or result')


def main():
    op,*args=sys.argv[1:]
    if op=='compile':
        compile_probes(Path(args[0])); return
    device,work,shelf_path,*rest=args
    work=Path(work); root=p2.native.checked(Path(shelf_path),device)
    if op=='seed':
        seed(root,work)
        with (work/'baseline.json').open('x') as f: json.dump(baseline(root),f)
        return
    need(op=='verify' and len(rest)==1,'bad invocation')
    aut=p2.native.checked(Path(rest[0]),device); need(aut!=root,'shared source sandbox')
    need(json.loads((work/'baseline.json').read_bytes())==baseline(root),'source directory changed')
    store,version=audit_rows(aut)
    parent,name,_=CASES[1]
    data=readback_and_compare(store,version,root/'Documents'/parent/(name+'.app'),work)
    counts={len(inventory(root/'Documents'/p/(n+'.app'))) for p,n,_ in CASES}
    scan_count=inspect_receipts(aut,counts)
    def xc(what):
        return json.loads(sp.check_output(['xcrun','xcresulttool','get','test-results',what,'--path',work/'P3.xcresult'],timeout=45))
    test_result(xc('summary'),xc('tests'))
    report=dict(schema=1, source=os.environ['GITHUB_SHA'], run=os.environ['GITHUB_RUN_ID'], attempt=os.environ['GITHUB_RUN_ATTEMPT'],
        deviceArtifact=p2.ci_input(), case=METHOD, simulator='iOS 26.2 Intel', configuration='Release', stored=data, completedInspectionJobs=scan_count,
        observations=['distinctLocalFilesShelf','onceNoIdentityFullCopyOffSelectionDiscarded','onceAbsentOnRestart','persistentRowReopened',
                      'onlyOneStoredGenerationNoSignedRow','wholeCASStreamMatchesSourceContentModesAndMtimeSeconds','bothSourcesRemainedReadOnlyAndUnchanged'],
        scope='Local simulator Files only; no physical device/provider revocation, running-job cancellation, signing, installation, or tracing all transient copies.')
    with (Path(os.environ['RUNNER_TEMP'])/'P3-verified.json').open('x') as f: json.dump(report,f,indent=2);f.write('\n')


if __name__=='__main__': main()
