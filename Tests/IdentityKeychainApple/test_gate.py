import plistlib,platform,tempfile,unittest
from unittest.mock import patch
from pathlib import Path as P
import run,project

class Gate(unittest.TestCase):
    @staticmethod
    def observation(phase,pid):
        return {**dict.fromkeys(run.CASES[phase],True),'pid':pid,'stage':phase,'result':'passed','simulatorProtectedDataAvailable':True}
    def test_requires_exact_second_pid_and_every_measured_result(self):
        valid=self.observation('second',22)
        self.assertTrue(run.validate(valid,'second',22)['nonmemberCannotConfirm'])
        for changed in ({'pid':21},{'stage':'first'},{'nonmemberCannotConfirm':False},{'exactCleanup':1},{'unwanted-ID':'not exported'}):
            with self.assertRaises(ValueError):run.validate({**valid,**changed},'second',22)
        del valid['deletedPersistentRefIsNotFound']
        with self.assertRaises(ValueError):run.validate(valid,'second',22)
        with self.assertRaises(ValueError):run.parse_pid('did not launch')
        for mandatory in ('reopenedModernAndBERFromPrivateStore','untouchedExactSourcesVerified','noImportOnDamagedMACOrWrongCredential'):
            with self.subTest(mandatory=mandatory),self.assertRaises(ValueError):
                run.validate({**self.observation('second',22),mandatory:False},'second',22)
        with self.assertRaises(ValueError):
            run.validate({**self.observation('first',11),'storedModernAndBERWithExactSources':False},'first',11)

    def test_denial_or_indeterminate_never_passes(self):
        with self.assertRaises(run.StageFailure) as supplied:
            run.validate({'result':'system-unavailable','osStatus':-34018,'stage':'production-keychain'},'first',1)
        self.assertEqual(supplied.exception.status,'system-unavailable')
        self.assertEqual(supplied.exception.osstatus,-34018)
        with self.assertRaises(run.StageFailure) as invalid:
            run.validate({'result':'system-unavailable','osStatus':0,'stage':'production-keychain'},'first',1)
        self.assertEqual(invalid.exception.status,'failed')
        with self.assertRaises(run.StageFailure) as protected:
            run.validate({**self.observation('first',1),'simulatorProtectedDataAvailable':False},'first',1)
        self.assertEqual(protected.exception.status,'system-unavailable')
        with self.assertRaises(ValueError):run.validate({'result':'failed','stage':'/do/not/publish'},'first',1)
    def test_project_layout_uses_committed_production_sources_without_fabricated_entitlements(self):
        # Source layout/code generation only; test double is confined to the missing XCFramework on Linux.
        sha=project.git(project.ROOT,'rev-parse','HEAD').decode().strip()
        revision='0a6149bff4fb00921ce0ec1811f726b166638095'
        with tempfile.TemporaryDirectory() as t:
            d=P(t);s=d/'spm/checkouts/OpenSSL';xc=s/'Frameworks/OpenSSL.xcframework';info={'LibraryIdentifier':'fixture-simulator','LibraryPath':'OpenSSL.framework','SupportedPlatform':'ios','SupportedPlatformVariant':'simulator','SupportedArchitectures':[platform.machine()]}
            h=xc/info['LibraryIdentifier']/info['LibraryPath']/'Headers';h.mkdir(parents=True);(h/'cms.h').write_text('/* fixture only */')
            (xc/'Info.plist').write_bytes(plistlib.dumps({'AvailableLibraries':[info]}));app=d/'root';app.mkdir()
            real=project.git
            def command(root,*cmd):
                if root==s:return revision.encode() if cmd==('rev-parse','HEAD') else b''
                # The real gate always uses git show. Here the new tests may still be uncommitted.
                if cmd[0]=='show' and cmd[1].split(':',1)[1].startswith('Tests/IdentityKeychainApple/'):
                    return (project.ROOT/cmd[1].split(':',1)[1]).read_bytes()
                return real(root,*cmd)
            bundle='com.raysec.tests.keychain-279a6559-a8fc-45d5-af07-ce8661792d99'
            with patch.object(project,'git',command):
                proj=project.configure(app,d/'spm',bundle,sha)
            pb=(proj/'project.pbxproj').read_text()
            for name in ('Probe.swift','PrivateMaterialStore.swift','P9FixtureReview.swift','PublicSigningInputs.swift','CertificateSecret.swift','FixtureReview.swift','CredentialRecovery.swift','metadata.c'):
                self.assertTrue((app/'Source'/name).is_file());self.assertIn('Source/'+name,pb)
            self.assertEqual((app/'Source/CertificateSecret.swift').read_bytes(),real(project.ROOT,'show',sha+':Feather/Backend/Security/CertificateSecret.swift'))
            self.assertIn(bundle,pb); self.assertIn('SUPPORTED_PLATFORMS = iphonesimulator',pb)
            for forbidden in ('CODE_SIGN_ENTITLEMENTS','keychain-access-groups','DEVELOPMENT_TEAM','PROVISIONING_PROFILE'):
                self.assertNotIn(forbidden,pb)
            self.assertIn(str(xc/info['LibraryIdentifier']/info['LibraryPath']),pb); self.assertIn('FRAMEWORK_SEARCH_PATHS',pb)
            self.assertTrue((app/'Headers/openssl/cms.h').is_file())
    def test_limited_exact_keychain_queries_and_synthetic_run_origin(self):
        text=P(__file__).with_name('Probe.swift').read_text()
        self.assertIn('#if targetEnvironment(simulator)',text);self.assertIn('catch CredentialError.missing',text)
        self.assertIn('CertificateSecret.insertOnlyIfAbsent(bytes,for:full)',text)
        self.assertIn('CredentialRecovery.prepare(profile:profile,key:key,password:secret)',text)
        self.assertIn('catch CredentialError.alreadyExists',text)
        self.assertIn('kSecAttrService as String:try service()',text);self.assertIn('kSecAttrAccount as String:account',text)
        self.assertIn('kSecValuePersistentRef as String:ref',text);self.assertNotIn('kSecMatchLimitAll',text)
        for bad in ('SecKeychainSetDefault','SecKeychainSetSearchList','SecItemDelete(','SecItemAdd(','SecPKCS12Import('):
            self.assertNotIn(bad,text)
        self.assertEqual(text.count('SecItemCopyMatching('),2)
        src=P(run.__file__).read_text()
        self.assertIn("simctl','create'",src);self.assertIn("simctl','delete',device",src)
        self.assertNotIn("'booted'",src)
if __name__=='__main__':unittest.main()
