from pathlib import Path
import importlib.util,os,plistlib,shutil,tempfile,unittest,uuid

here=Path(__file__).parent
spec=importlib.util.spec_from_file_location('p13_run_targeted',here/'run.py')
run=importlib.util.module_from_spec(spec);spec.loader.exec_module(run)
target=run.targeted;shelf=run.shelf


class Rig:
    def __init__(self,install_error=None,reads=(None,)):
        self.bid=target.new_identity();self.expected=Path('/synthetic/FixtureShelf.app')
        self.calls=[];self.install_error=install_error;self.reads=list(reads)
    def sim(self,stage,cmd,app,limit):
        self.calls.append(cmd)
        if self.install_error:raise self.install_error
    def attest_bundle(self):
        self.calls.append('read');result=self.reads.pop(0)
        if result:raise result


class TargetedTests(unittest.TestCase):
    def admit(self,rig):
        facts={'installAttempts':0}
        target.admit_once(rig,facts,shelf.CommandError,shelf.AdmissionError)
        return facts
    def test_one_scoped_install_no_full_inventory(self):
        r=Rig();self.assertEqual(self.admit(r)['outcome'],'specific-bundle-matched-after-returned')
        self.assertEqual(r.calls,['install','read'])
    def test_timed_out_transaction_is_resolved_only_by_direct_evidence(self):
        r=Rig(shelf.CommandError('install','timeout'),[shelf.CommandError('lookup','timeout'),None])
        self.assertEqual(self.admit(r)['outcome'],'specific-bundle-matched-after-client-timeout')
        self.assertEqual(r.calls,['install','read','read'])
    def test_unknown_or_wrong_bundle_is_not_absence(self):
        for inst,reads,end in [(None,[shelf.AdmissionError('bad identity')],['install','read']),
                               (None,[shelf.CommandError('lookup','exit')],['install','read']),
                               (shelf.CommandError('install','timeout'),[shelf.CommandError('lookup','timeout')]*2,['install','read','read']),
                               (shelf.CommandError('install','exit'),[],['install'])]:
            r=Rig(inst,reads)
            with self.assertRaises(shelf.AdmissionError):self.admit(r)
            self.assertEqual(r.calls,end)
    def test_preexisting_id_or_duplicate_attempt_rejected(self):
        for bid,n in [('com.raysec.feather',0),(target.new_identity(),1)]:
            r=Rig();r.bid=bid
            with self.assertRaises(shelf.AdmissionError):target.admit_once(r,{'installAttempts':n},shelf.CommandError,shelf.AdmissionError)
            self.assertFalse(r.calls)
        self.assertEqual(len({target.new_identity() for _ in range(128)}),128)
    def test_tool_resolution_does_not_substitute_different_sdk(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);path=root/'usr/bin/simctl';path.parent.mkdir(parents=True);path.write_text('');path.chmod(0o700)
            outside=root/'alternate';outside.write_text('');outside.chmod(0o700)
            self.assertEqual(target.owned_simctl(path,root),path.resolve(strict=True))
            self.assertIsNone(target.owned_simctl(outside,root))
    def test_sdk_parent_alias_preserves_owned_real_tool_only(self):
        # macOS /var/folders can be an alias of /private/var/folders. Use an
        # actual directory symlink on every OS; do not mock Path.resolve.
        with tempfile.TemporaryDirectory() as temp:
            base=Path(temp)
            sdk=base/'physical'/'Chosen.app';foreign=base/'physical'/'Other.app'
            for directory in (sdk,foreign):
                binary=directory/'usr/bin/simctl';binary.parent.mkdir(parents=True)
                binary.write_text('fixture');binary.chmod(0o700)
            alias=base/'logical';alias.symlink_to(base/'physical',target_is_directory=True)
            chosen=alias/'Chosen.app';tool=chosen/'usr/bin/simctl'
            self.assertNotEqual(tool,tool.resolve(strict=True))
            self.assertEqual(target.owned_simctl(tool,chosen),tool.resolve(strict=True))
            self.assertEqual(target.owned_simctl(tool,sdk),tool.resolve(strict=True))
            self.assertIsNone(target.owned_simctl(alias/'Other.app/usr/bin/simctl',chosen))
            tool.chmod(0o600)
            self.assertIsNone(target.owned_simctl(tool,chosen))
    def test_fresh_owned_boot_and_runtime(self):
        dev=str(uuid.uuid4());name='Feather-P13-'+str(uuid.uuid4());r=run.native_host.RUNTIME
        row=dict(udid=dev.upper(),name=name,isAvailable=True,state='Booted')
        self.assertTrue(target.owned_booted({r:[row]},r,dev,name))
        for rows in [{r:[{**row,'state':'Shutdown'}]}, {r:[{**row,'isAvailable':False}]},
                     {r:[{**row,'name':'other'}]}, {'other':[row]}, {r:[row,row]}]:
            self.assertFalse(target.owned_booted(rows,r,dev,name))
    def test_actual_targeted_subprocess_and_bundle_identity(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp);dev=str(uuid.uuid4()).upper();bid=target.new_identity()
            src=root/'FixtureShelf.app';src.mkdir()
            (src/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bid,CFBundleExecutable='FixtureShelf',
                CFBundleVersion='1',UIFileSharingEnabled=True,LSSupportsOpeningDocumentsInPlace=True)))
            (src/'FixtureShelf').write_bytes(b'synthetic executable')
            dest=root/'CoreSimulator'/'Devices'/dev/'data/Containers/Bundle/Application'/str(uuid.uuid4())/'FixtureShelf.app'
            shutil.copytree(src,dest)
            cli=root/'scoped-cli'
            cli.write_text('#!/bin/sh\ncase "$1:$2:$3:$4" in\n'
                '"install:'+dev+':'+str(src)+':") exit 0;;\n'
                '"get_app_container:'+dev+':'+bid+':app") echo "'+str(dest)+'";;\n*) exit 9;;\nesac\n')
            cli.chmod(0o700)
            facts={'installAttempts':0,'operations':[]}
            h=run.ScopedHost(dev,src,bid,facts,simctl=cli)
            target.admit_once(h,facts,shelf.CommandError,shelf.AdmissionError)
            self.assertEqual(facts['installAttempts'],1)
            self.assertEqual([x['stage'] for x in facts['operations']],['install-owned-unique-shelf','locate-specific-shelf'])
            (dest/'FixtureShelf').write_bytes(b'different')
            with self.assertRaisesRegex(shelf.AdmissionError,'identity-mismatch'):h.attest_bundle()

if __name__=='__main__':unittest.main()
