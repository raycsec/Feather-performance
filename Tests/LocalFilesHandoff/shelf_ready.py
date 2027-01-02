"""Bounded admission for an independent Files source on one owned simulator.
Never substitute an app's own Documents container or infer success from a timeout.
"""
import hashlib
import json
import os
import plistlib
import re
import stat
import subprocess
import time
import uuid
from pathlib import Path


class AdmissionError(RuntimeError):
    pass


class CommandError(AdmissionError):
    def __init__(self, stage, kind):
        super().__init__(stage + '-' + kind)
        self.kind = kind


def outcome(stderr):
    # Bounded domains/codes only. Never publish raw device inventories, paths or AX trees.
    codes = re.findall(r'(?:domain=|Error Domain=)([a-zA-Z][a-zA-Z0-9.]{0,60})[, ]+(?:code|Code)=(-?\d{1,8})', stderr, re.I)
    return [[d, int(n)] for d, n in codes[:3]]


class Host:
    def __init__(self, dev, expected, expected_id, evidence, clock=time.monotonic, save=None):
        if str(uuid.UUID(dev)).lower() != dev.lower():
            raise AdmissionError('invalid-owned-simulator')
        self.dev, self.expected, self.bid = dev, expected, expected_id
        self.evidence, self.clock = evidence, clock
        self.deadline = clock() + 450
        self.save = save

    def command(self, stage, argv, limit, stdin=None):
        start = self.clock()
        left = min(limit, self.deadline-start)
        if left <= 0:
            raise AdmissionError('shelf-admission-deadline')
        item = {'stage':stage, 'state':'started'}
        self.evidence['operations'].append(item)
        if self.save: self.save()
        try:
            r = subprocess.run(argv, input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=left)
            if r.returncode:
                item.update(exit=r.returncode, errors=outcome(r.stderr[:8192].decode('utf8', 'replace')))
                raise CommandError(stage, 'exit')
            item['exit'] = 0
            return r.stdout
        except subprocess.TimeoutExpired:
            item['timeout'] = True
            raise CommandError(stage, 'timeout') from None
        finally:
            item['seconds'] = round(self.clock()-start, 2)
            item['state'] = 'finished'
            if self.save: self.save()
            print(json.dumps(item,sort_keys=True), flush=True)

    def sim(self, stage, action, *args, limit):
        return self.command(stage, ['xcrun','simctl',action,self.dev,*map(str,args)], limit)

    def ready_registry(self):
        # A bootstatus success only describes boot. Ask MobileInstallation for
        # its *actual* registry and verify that it contains system applications.
        raw = self.sim('query-install-registry','listapps',limit=18)
        if not 0 < len(raw) <= 8*1024*1024:
            raise AdmissionError('invalid-registry-size')
        try:
            apps = plistlib.loads(raw)
        except plistlib.InvalidFileException:
            xml = self.command('decode-registry',['/usr/bin/plutil','-convert','xml1','-o','-','--','-'],8,raw)
            apps = plistlib.loads(xml)
        if not isinstance(apps,dict) or not any(
                isinstance(k,str) and k.startswith('com.apple.') and isinstance(v,dict)
                for k,v in apps.items()):
            raise AdmissionError('install-registry-not-ready')
        return self.bid in apps

    def attest_bundle(self):
        raw = self.sim('locate-shelf-bundle','get_app_container',self.bid,'app',limit=16)
        path = Path(raw.decode().strip())
        if not matches_bundle(self.dev, path, self.expected, self.bid):
            raise AdmissionError('installed-shelf-identity-mismatch')

    def install(self):
        self.sim('install-external-shelf','install',self.expected,limit=120)

    def reboot(self):
        self.sim('recover-owned-shutdown','shutdown',limit=32)
        self.sim('recover-owned-boot','boot',limit=35)
        self.sim('recover-owned-boot-completion','bootstatus','-b',limit=145)


def matches_bundle(dev, installed, expected, bid):
    # Restrict file inspection to the exact simulator's bundle tree. No raw
    # container paths need to leave this disposable synthetic runner.
    try:
        p = installed.resolve(strict=True)
        if installed.is_symlink() or not p.is_dir() or p.name != expected.name: return False
        owner = p.parent
        if str(uuid.UUID(owner.name)).lower()!=owner.name.lower(): return False
        if owner.parent.parts[-7:] != ('CoreSimulator','Devices',dev,'data','Containers','Bundle','Application'): return False
        for app in [p,expected]:
            plist = app/'Info.plist'
            if plist.is_symlink() or not 0 < plist.stat().st_size < 1024*1024: return False
            info = plistlib.loads(plist.read_bytes())
            if (info.get('CFBundleIdentifier'),info.get('CFBundleExecutable'),info.get('CFBundleVersion'),
                info.get('UIFileSharingEnabled'),info.get('LSSupportsOpeningDocumentsInPlace')) != (bid,'FixtureShelf','1', True,True): return False
        return binary_hash(p/'FixtureShelf') == binary_hash(expected/'FixtureShelf')
    except (OSError,ValueError,plistlib.InvalidFileException): return False


def binary_hash(path):
    with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as f:
        s=os.fstat(f.fileno())
        if not stat.S_ISREG(s.st_mode) or not 0<s.st_size<=16*1024*1024:
            raise AdmissionError('unexpected-shelf-executable')
        return hashlib.file_digest(f,'sha256').hexdigest()


def registry(host, evidence, attempts, sleep):
    for i in range(attempts):
        try:
            present=host.ready_registry()
            evidence['registry'].append('registered' if present else 'ready-absent')
            return present
        except CommandError:
            evidence['registry'].append('unreachable')
            if i+1==attempts: raise
            sleep(2)
    raise AdmissionError('install-registry-not-ready')


def admit(host,evidence,sleep=time.sleep):
    # Only our unique freshly-created simulator is allowed here. Refuse pre-
    # existing shelf even if it happens to have the same identifier and bytes.
    if registry(host,evidence,3,sleep):
        raise AdmissionError('shelf-already-present-on-fresh-device')
    for attempt in (1,2):
        evidence['installAttempts']=attempt
        try:
            host.install()
            rpc='returned'
        except CommandError as e:
            if e.kind!='timeout': raise
            rpc='timeout'
        present=registry(host,evidence,3,sleep)
        if not present and rpc=='timeout':
            sleep(2)
            present=registry(host,evidence,2,sleep)
        if present:
            host.attest_bundle()
            evidence['outcome']='registered-after-'+rpc
            return
        if rpc!='timeout':
            raise AdmissionError('install-returned-without-registration')
        if attempt==2:
            raise AdmissionError('unregistered-after-final-install-timeout')
        # One recovery of only the owned device. The previous simctl client may
        # have timed out after MobileInstallation committed: check AGAIN after
        # restart, before considering a new install. Never retry on an uncertain
        # registry, explicit error, untrusted identity or mismatched container.
        host.reboot()
        if registry(host,evidence,3,sleep):
            host.attest_bundle()
            evidence['outcome']='registered-after-owned-reboot'
            return
