import importlib.util
from pathlib import Path
import plistlib, shutil, subprocess, tempfile, unittest, uuid
from unittest.mock import patch
spec=importlib.util.spec_from_file_location('shelf_ready',Path(__file__).with_name('shelf_ready.py'))
s=importlib.util.module_from_spec(spec);spec.loader.exec_module(s)

class Rig:
    def __init__(self,reg,inst,attest=True):
        self.reg=iter(reg);self.inst=iter(inst);self.good=attest;self.actions=[]
    def read(self,seq):
        a=next(seq)
        if isinstance(a,Exception):raise a
        return a
    def ready_registry(self):self.actions.append('read');return self.read(self.reg)
    def install(self):self.actions.append('install');return self.read(self.inst)
    def attest_bundle(self):
        self.actions.append('verify')
        if not self.good:raise s.AdmissionError('mismatch')
    def reboot(self):self.actions.append('restart')
def timeout():return s.CommandError('install-external-shelf','timeout')
class Admission(unittest.TestCase):
    def go(self,rig):
        e={'registry':[]};s.admit(rig,e,sleep=lambda n:None);return e
    def test_normal_install_attested(self):
        r=Rig([False,True],[None]);self.assertEqual(self.go(r)['outcome'],'registered-after-returned')
        self.assertEqual(r.actions,['read','install','read','verify'])
    def test_timeout_after_commit_never_reinstalls(self):
        for reg in ([False,True],[False,False,True]):
            r=Rig(reg,[timeout()]);self.assertEqual(self.go(r)['outcome'],'registered-after-timeout')
            self.assertEqual(r.actions.count('install'),1);self.assertNotIn('restart',r.actions)
    def test_reconcile_across_reboot(self):
        r=Rig([False,False,False,True],[timeout()]);self.assertEqual(self.go(r)['outcome'],'registered-after-owned-reboot')
        self.assertEqual(r.actions.count('install'),1);self.assertEqual(r.actions.count('restart'),1)
    def test_retry_once_after_restart_only_if_verified_absent(self):
        r=Rig([False,False,False,False,True],[timeout(),None]);self.assertEqual(self.go(r)['installAttempts'],2)
        self.assertEqual(r.actions,['read','install','read','read','restart','read','install','read','verify'])
    def test_timeout_absent_twice_fails_closed(self):
        r=Rig([False]*6,[timeout(),timeout()])
        with self.assertRaisesRegex(s.AdmissionError,'final-install-timeout'):self.go(r)
        self.assertEqual(r.actions.count('install'),2);self.assertEqual(r.actions.count('restart'),1)
    def test_existing_wrong_or_unconfirmed_never_accepted(self):
        for reg,inst,good,n,msg in [
            ([True],[],True,0,'already-present'),([False,True],[None],False,1,'mismatch'),
            ([False,False],[None],True,1,'without-registration'),
            ([False],[s.CommandError('install','exit')],True,1,'install-exit'),
            ([False]+[s.CommandError('query','timeout')]*3,[timeout()],True,1,'query-timeout')]:
            r=Rig(reg,inst,good)
            with self.assertRaisesRegex(s.AdmissionError,msg):self.go(r)
            self.assertEqual(r.actions.count('install'),n);self.assertNotIn('restart',r.actions)
    def test_exact_device_bundle_and_binary(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);dev=str(uuid.uuid4()).upper();bid='org.example.feather.picker-shelf'
            src=root/'FixtureShelf.app';src.mkdir()
            src.joinpath('Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bid,CFBundleExecutable='FixtureShelf',
                CFBundleVersion='1',UIFileSharingEnabled=True,LSSupportsOpeningDocumentsInPlace=True)))
            src.joinpath('FixtureShelf').write_bytes(b'original fixture')
            p=root/'CoreSimulator'/'Devices'/dev/'data/Containers/Bundle/Application'/str(uuid.uuid4())/'FixtureShelf.app'
            shutil.copytree(src,p)
            self.assertTrue(s.matches_bundle(dev,p,src,bid));self.assertFalse(s.matches_bundle(str(uuid.uuid4()),p,src,bid))
            self.assertFalse(s.matches_bundle(dev,p,src,bid+'.other'));p.joinpath('FixtureShelf').write_bytes(b'changed')
            self.assertFalse(s.matches_bundle(dev,p,src,bid));p.joinpath('FixtureShelf').unlink()
            p.joinpath('FixtureShelf').symlink_to(src/'FixtureShelf')
            self.assertFalse(s.matches_bundle(dev,p,src,bid))
    def test_registry_and_privacy(self):
        e={'operations':[]};h=s.Host(str(uuid.uuid4()),Path('.'),'test',e)
        with patch.object(h,'sim',return_value=plistlib.dumps({'com.apple.springboard':{},'test':{}})):
            self.assertTrue(h.ready_registry())
        with patch.object(h,'sim',return_value=plistlib.dumps({'test':{}})):
            with self.assertRaisesRegex(s.AdmissionError,'not-ready'):h.ready_registry()
        with patch.object(h,'sim',return_value=b'{ mock }'),patch.object(h,'command',return_value=plistlib.dumps({'com.apple.Files':{}})):
            self.assertFalse(h.ready_registry())
        self.assertEqual(s.outcome('Error Domain=IXErrorDomain Code=2 "path /Users/runner/PRIVATE"'),[['IXErrorDomain',2]])
    def test_real_subprocess_and_failure_record(self):
        import sys,io,contextlib
        facts={'operations':[]}
        h=s.Host(str(uuid.uuid4()),Path('.'),'test',facts)
        log=io.StringIO()
        with contextlib.redirect_stdout(log):
            self.assertEqual(h.command('ok',[sys.executable,'-c','print(123)'],3),b'123\n')
            with self.assertRaisesRegex(s.CommandError,'bad-exit'):
                h.command('bad',[sys.executable,'-c','import sys;sys.stderr.write("Error Domain=IXErrorDomain Code=2 PRIVATE");sys.exit(4)'],3)
            with self.assertRaisesRegex(s.CommandError,'slow-timeout'):
                h.command('slow',[sys.executable,'-c','import time;time.sleep(2)'],.05)
        self.assertEqual(facts['operations'][1]['errors'],[['IXErrorDomain',2]])
        self.assertNotIn('PRIVATE',log.getvalue());self.assertTrue(facts['operations'][2]['timeout'])
        h.deadline=0
        with self.assertRaisesRegex(s.AdmissionError,'deadline'): h.command('late',['false'],3)
if __name__=='__main__':unittest.main()
