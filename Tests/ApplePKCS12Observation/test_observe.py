import json, os, subprocess, sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
import run


class Observations(unittest.TestCase):
    def test_controls_are_current_and_require_exact_public_leaf(self):
        def row(s,i,m):return dict(osStatus=s,identityCount=i,matchingPublicLeafCount=m)
        rows=dict(knownIdentity=row(0,1,1),wrongCredential=row(-1,0,0),damagedMac=row(-9,0,0),publicCertificateOnly=row(0,0,0))
        r=dict(schema=1,os='fixture',run='one',observations=rows)
        self.assertTrue(run.validate(r,'one'))
        with self.assertRaises(ValueError):run.validate(r,'old')
        for name,bad in [('knownIdentity',row(0,1,0)),('damagedMac',row(0,0,0)),('wrongCredential',row(-1,1,0)),('publicCertificateOnly',row(0,1,0))]:
            with patch.dict(rows,{name:bad}),self.assertRaises(ValueError):run.validate(r,'one')

    def test_historical_certificate_only_observations_are_separate(self):
        def row(s,i,m):return dict(osStatus=s,identityCount=i,matchingPublicLeafCount=m)
        rows=dict(knownIdentity=row(0,1,1),wrongCredential=row(-1,0,0),damagedMac=row(-9,0,0),
                  publicCertificateOnly=row(0,0,0),historicalRC2CertOnly=row(-1,0,0),historicalTDESCertOnly=row(0,0,0))
        r=dict(schema=1,os='fixture',run='one',observations=rows)
        self.assertTrue(run.validate(r,'one',history=True))
        with self.assertRaises(ValueError):run.validate(r,'one')
        with patch.dict(rows,{'historicalRC2CertOnly':row(0,1,0)}),self.assertRaises(ValueError):run.validate(r,'one',history=True)
        with tempfile.TemporaryDirectory() as t:
            root=Path(t); app=root/'app';app.mkdir()
            certs=root/'test'/'certs';certs.mkdir(parents=True)
            (certs/'v3-certs-RC2.p12').write_bytes(b'x'*1568)
            with self.assertRaises(ValueError):run.copy_public_history(root,app)
            self.assertEqual(list(app.iterdir()),[])

    def test_published_certificate_only_cases_use_the_actual_fixture_password_not_a_cli_mode(self):
        src=(run.HERE/'Probe.m').read_text()
        self.assertNotIn('published-v3-certs-test',src)
        for source in ('v3-certs-RC2','v3-certs-TDES'):
            self.assertIn('observe(@"'+source+'", @"v3-certs", nil)',src)

    def test_vendored_upstream_certificates_are_the_two_immutable_known_files_only(self):
        public=run.HERE/'public-vectors'
        self.assertEqual({x.name for x in (public/'test/certs').iterdir()},set(run.PUBLIC_HISTORY))
        with tempfile.TemporaryDirectory() as t:
            app=Path(t)
            run.copy_public_history(public,app)
            for name,digest in run.PUBLIC_HISTORY.items():
                self.assertEqual(run.hashlib.sha256((app/name).read_bytes()).hexdigest(),digest)
        ci=(run.HERE.parents[1]/'.github/workflows/feather-performance.yml').read_text()
        self.assertIn('--public-history-source Tests/ApplePKCS12Observation/public-vectors',ci)

    def test_modern_synthetic_input_and_bad_mac_in_host_library(self):
        with tempfile.TemporaryDirectory() as t:
            root=Path(t);app=root/'test.app';app.mkdir()
            pw=run.generate(root,app,'openssl')
            protected=(app/'generated.p12').read_bytes()
            broken=(app/'damaged-mac.p12').read_bytes()
            self.assertEqual(len(protected),len(broken))
            self.assertEqual(sum(a!=b for a,b in zip(protected,broken)),1)
            self.assertTrue((root/'fresh.encrypted').read_bytes().startswith(b'-----BEGIN ENCRYPTED PRIVATE KEY-----'))
            self.assertEqual({p.name for p in app.iterdir()},{'known-leaf.der','generated.p12','damaged-mac.p12','public-certificate-only.p12'})
            def info(name,pword):
                return subprocess.run(['openssl','pkcs12','-noout','-info','-in',str(app/name),'-passin','env:PW'],
                                      env={'PATH':os.environ['PATH'],'PW':pword,'LC_ALL':'C'},capture_output=True)
            success=info('generated.p12',pw)
            self.assertEqual(success.returncode,0)
            self.assertIn(b'MAC: sha256, Iteration 100000',success.stderr)
            self.assertGreaterEqual(success.stderr.count(b'AES-256-CBC, Iteration 100000, PRF hmacWithSHA256'),2)
            self.assertNotEqual(info('generated.p12','known-wrong').returncode,0)
            self.assertNotEqual(info('damaged-mac.p12',pw).returncode,0)
            self.assertEqual(info('public-certificate-only.p12',pw).returncode,0)

    def test_is_test_only_not_user_input_or_key_export(self):
        src=(run.HERE/'Probe.m').read_text()
        self.assertIn('!TARGET_OS_SIMULATOR || !TARGET_OS_IOS',src)
        self.assertIn('SecPKCS12Import(',src)
        for prohibited in ['SecItemAdd(', 'SecItemDelete(', 'SecKeyCopyExternalRepresentation(', 'SecIdentityCopyPrivateKey(', 'SecTrustEvaluate(', 'SecPKCS12Export(']:
            self.assertNotIn(prohibited,src)
        self.assertNotIn('argv[',src)

    def test_no_apple_yields_skip_not_success(self):
        with tempfile.TemporaryDirectory() as d, patch.object(sys,'platform','linux'):
            path=Path(d)/'status.json'
            self.assertEqual(run.observe(path,'openssl','',''),77)
            report=json.loads(path.read_text())
            self.assertEqual(report['outcome'],'not-run')
            self.assertNotIn('observations',report)
            with self.assertRaises(ValueError):run.observe(path,'openssl','','')


if __name__=='__main__':unittest.main()
