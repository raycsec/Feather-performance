import contextlib,io,json,os,pathlib,plistlib,subprocess,sys,tempfile,time,unittest
from unittest import mock
import prepare
P=pathlib.Path
class Inputs(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.t=P(self.tmp.name);self.source=self.t/'donor';self.source.mkdir()
    def git(self,*args):
        return subprocess.check_output(['git','-C',str(self.source),*args],stderr=subprocess.DEVNULL,text=True).strip()
    def donor(self,*,bad=False,link=False,filter=True):
        self.git('init','-q')
        if filter:self.git('config','uploadpack.allowFilter','true')
        xc=self.source/prepare.XC;xc.mkdir(parents=True)
        frame=self.source/prepare.FRAME;headers=frame/'Headers';headers.mkdir(parents=True)
        for name in ('cms.h','evp.h'):(headers/name).write_text('/* inert fixture, never compiled */')
        (frame/'OpenSSL').write_bytes(b'synthetic opaque binary - not a platform success')
        (frame/'OpenSSL').chmod(0o755)
        lib={'SupportedPlatform':'ios','SupportedPlatformVariant':'simulator','LibraryPath':'OpenSSL.framework','BinaryPath':'OpenSSL.framework/OpenSSL','LibraryIdentifier':prepare.SLICE,'SupportedArchitectures':['arm64','x86_64']}
        if bad:lib['SupportedPlatformVariant']='device'
        (self.source/prepare.INFO).write_bytes(plistlib.dumps({'AvailableLibraries':[lib]}))
        (xc/'other-platform').mkdir();(xc/'other-platform/not-needed').write_bytes(b'not a dependency of the probes')
        (self.source/'Pkg.swift').write_text('NOT to be executed or downloaded')
        if link:(headers/'unexpected.h').symlink_to('cms.h')
        self.git('add','--all');self.git('-c','user.name=fixture','-c','user.email=unit@invalid','commit','-qm','self-owned fixtures')
        return self.git('rev-parse','HEAD')
    def fetch(self,rev):
        dst=self.t/'private'
        with contextlib.redirect_stdout(io.StringIO()):return prepare.acquire(dst,self.source.as_uri(),rev,synthetic=True,seconds=12)
    def test_sparse_server_only_required_blobs_no_upstream_tip_assumption(self):
        rev=self.donor()
        # Branch tip moves after pin. Use the frozen Git commit (and its working bytes).
        (self.source/prepare.FRAME/'OpenSSL').write_bytes(b'new content');self.git('add','.');self.git('-c','user.name=fixture','-c','user.email=unit@invalid','commit','-qm','new upstream tip')
        binary,r=self.fetch(rev);self.assertEqual(binary.read_bytes(),b'synthetic opaque binary - not a platform success');self.assertEqual(r['checkout'],rev)
        self.assertFalse((self.t/'private/checkouts/OpenSSL'/prepare.XC/'other-platform').exists())
        self.assertFalse((self.t/'private/checkouts/OpenSSL/Pkg.swift').exists());self.assertEqual(r['pinnedFileCount'],4)
        # Even the ignored donor blobs are missing from this partial object store.
        objects=subprocess.check_output(['git','-C',str(self.t/'private/checkouts/OpenSSL'),'cat-file','--batch-all-objects','--batch-check=%(objectname)'],stderr=subprocess.DEVNULL).decode().splitlines()
        self.assertNotIn(self.git('rev-parse',rev+':Pkg.swift'),objects)
    def test_consumer_rechecks_original_bytes_and_extra_files(self):
        revision=self.donor();binary,_=self.fetch(revision);repo=self.t/'private/checkouts/OpenSSL'
        extra=binary.parent/'Headers/local-not-pinned.h';extra.write_text('extra')
        with contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(prepare.Fail,'extra-or-missing'):prepare.verify_bytes(repo,revision)
            extra.unlink();before=binary.read_bytes();binary.write_bytes(b'z'*len(before))
            with self.assertRaisesRegex(prepare.Fail,'changed-pinned-bytes'):prepare.verify_bytes(repo,revision)
    def test_server_ignoring_filter_is_not_a_silent_full_clone(self):
        rev=self.donor(filter=False)
        with self.assertRaisesRegex(prepare.Fail,'unsupported-blob-filter'):self.fetch(rev)
    def test_wrong_platform_and_symlinks_are_rejected(self):
        with self.assertRaisesRegex(prepare.Fail,'not-pinned-dual-simulator'):self.fetch(self.donor(bad=True))
    def test_symlink_is_not_executed_or_followed(self):
        with self.assertRaisesRegex(prepare.Fail,'not-a-plain-framework-file'):self.fetch(self.donor(link=True))
    def test_wrong_pin_and_credential_inheritance(self):
        with self.assertRaisesRegex(prepare.Fail,'unapproved-source'):prepare.acquire(self.t/'x','https://example.org',prepare.REV)
        with mock.patch.dict(os.environ,{'GITHUB_TOKEN':'do-not-pass','GIT_CONFIG_COUNT':'9','HTTPS_PROXY':'http://a:b@invalid','https_proxy':'http://a:b@invalid'}):
            e=prepare.cleanenv(self.t)
            self.assertFalse({'GITHUB_TOKEN','GIT_CONFIG_COUNT','HTTPS_PROXY','https_proxy'} & set(e))
            self.assertEqual(e['GIT_CONFIG_GLOBAL'],os.devnull);self.assertEqual(e['GIT_TERMINAL_PROMPT'],'0')
    def test_deadline_kills_hung_group(self):
        t=time.monotonic()
        with self.assertRaisesRegex(prepare.Fail,'controlled-timeout'):
            prepare.execute([sys.executable,'-c','import time; time.sleep(20)'],'controlled',prepare.cleanenv(self.t,True),t+.1)
        self.assertLess(time.monotonic()-t,3)
    def test_workflow_dags_do_not_link_full_resolve_to_identity(self):
        s=(prepare.ROOT/'.github/workflows/feather-performance.yml').read_text().split('  p2_release_picker:',1)[1]
        order=['id: p8_probe_input','id: p8_keychain','id: p8_review_ui','id: picker_artifact','id: picker_inputs','id: picker_boot','id: release_ui_build']
        self.assertEqual(sorted(order,key=s.index),order)
        for a,b in [('p8_keychain','p8_probe_input'),('p8_review_ui','p8_probe_input'),('picker_artifact','isolation_checkout'),('picker_inputs','picker_artifact'),('picker_boot','picker_inputs')]:
            block=s.split('id: '+a+'\n',1)[1].split('      - ',1)[0]
            self.assertIn("!cancelled() && steps."+b+".outcome == 'success'",block)
            self.assertNotIn('continue-on-error:',block)
        self.assertEqual(s.count('--spm "$RUNNER_TEMP/feather-p8-probe-spm"'),2)
        self.assertEqual(s.count('run: bash Tests/P2UI/run.sh prepare'),1)
        self.assertEqual(s.count('run: bash Tests/P3UI/run.sh test'),1)
    def test_apple_guard_rejects_actual_device_build_for_matching_cpu(self):
        calls=[]
        def x(cmd,*args,**kw):
            calls.append(cmd)
            return b"platform IOSSIMULATOR\n" if 'vtool' in cmd and 'arm64' in cmd else b"platform IOS\n"
        with mock.patch.object(prepare,'execute',side_effect=x),self.assertRaisesRegex(prepare.Fail,'not-an-ios-simulator-image'):
            prepare.actual_platform(self.t/'OpenSSL',{})
        self.assertIn(['xcrun','lipo',self.t/'OpenSSL','-verify_arch','x86_64'],calls)
    def test_real_project_lockfile(self):prepare.lockpins(prepare.ROOT)
if __name__=='__main__':unittest.main()
