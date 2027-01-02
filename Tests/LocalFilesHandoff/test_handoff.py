import hashlib, importlib.util,json, pathlib,sqlite3,tempfile,unittest,uuid,os
from unittest.mock import patch
R=pathlib.Path(__file__).resolve().parents[2];P=pathlib.Path
def mod(name,path):
    spec=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
run=mod('p13runner',R/'Tests/LocalFilesHandoff/run.py')
class LocalHandoff(unittest.TestCase):
    def test_fixture_independent_and_readonly(self):
        with tempfile.TemporaryDirectory() as t:
            root=P(t)
            with patch.object(run,'tool',return_value=''):
                app=run.build_shelf(root,'arm64')
            downloads=root/'Documents/Downloads'; downloads.mkdir(parents=True)
            marker=root/'Documents/Feather QA Source';marker.mkdir()
            for path,raw in [(downloads/run.source_case()[1],(app/'P14Good.bin').read_bytes()),
                             (downloads/'Feather-QA-Broken.ipa',(app/'P14Bad.bin').read_bytes()),
                             (marker/'Origin.txt',run.MARKER)]:
                path.write_bytes(raw);path.chmod(0o444)
            case,bad=run.attest_published(root)
            self.assertEqual(case[2:5],run.gate.SMALL[2:5]);self.assertIn(b'negative',bad)
            self.assertEqual((root/'Documents/Downloads'/case[1]).stat().st_mode&0o777,0o444)
            self.assertEqual((root/'Documents/Downloads/Feather-QA-Broken.ipa').stat().st_mode&0o777,0o444)
    def test_missing_receipt_cannot_pass(self):
        with tempfile.TemporaryDirectory() as t:
            with self.assertRaisesRegex(run.gate.native.Stop,'receiptUnavailable'):
                run.gate.native.stored_record(P(t),run.gate.SMALL)
    def test_complete_storage_evidence_required(self):
        with tempfile.TemporaryDirectory() as t:
            root=P(t);s=root/'Library/Application Support';s.mkdir(parents=True)
            c=run.gate.SMALL;vid=str(uuid.uuid4())
            v=s/'FeatherBundleSnapshots-v1'/vid;v.mkdir(parents=True)
            manifest=b'FSOBJ01\0'+vid.encode()+b'fixture'; seal=hashlib.sha256(manifest).digest()
            (v/'manifest').write_bytes(manifest);(v/'seal').write_bytes(seal)
            db=sqlite3.connect(s/'Feather.sqlite');db.execute('create table ZIMPORTED (ZUUID, ZIDENTIFIER)');db.execute('insert into ZIMPORTED values (?,?)',(vid,c[2]));db.commit();db.close()
            rec=s/'FeatherOriginalImportIndex-v1/records'/f'{c[4]}-{c[3]}.json';rec.parent.mkdir(parents=True)
            checksum=hashlib.sha256(f'Feather-Original-IPA/v1\n{c[4]}\n{c[3]}\n{vid}\n{seal.hex()}'.encode()).hexdigest()
            obj=dict(schema=1,original=dict(sha256=c[4],byteCount=c[3]),versionID=vid,manifestSHA256=seal.hex(),checksum=checksum);rec.write_text(json.dumps(obj))
            self.assertTrue(run.gate.native.stored_record(root,c)['libraryRecordMatches'])
            (v/'seal').write_bytes(bytes(32))
            with self.assertRaisesRegex(run.gate.native.Stop,'manifestMismatch'):run.gate.native.stored_record(root,c)
    def test_new_action_localized_in_every_supported_language(self):
        d=json.loads((R/'Feather/Resources/ExternalDocuments.xcstrings').read_text())['strings']
        self.assertEqual(set(d['document.selectMultiple']['localizations']),set(d['document.title']['localizations']))
        for v in d['document.selectMultiple']['localizations'].values():self.assertTrue(v['stringUnit']['value'].strip())
    def test_apple_case_built_in_test_target_only(self):
        case=(R/'Tests/LocalFilesHandoff/PickerCase.swift').read_text();gate=(R/'Tests/P2UI/gate.py').read_text()
        self.assertIn("Tests/LocalFilesHandoff/PickerCase.swift",gate)
        self.assertIn('open.tap(); markPickerStage("confirmed")',case)
        self.assertIn('count.label == "1 / 2"',case)
        self.assertIn('count.label == "1 / 1"',case)
        self.assertIn('app.terminate(); try launch()',case)
        self.assertNotIn('launchEnvironment',case)
        self.assertNotIn('documentPicker(',case)
        self.assertNotIn('FixtureShelf', (R/'Feather.xcodeproj/project.pbxproj').read_text())
if __name__=='__main__':unittest.main()
