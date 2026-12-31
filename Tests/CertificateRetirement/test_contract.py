"""Linux checks for the transaction contract. Not a replacement for Apple's Core Data test."""
import pathlib, plistlib, sqlite3, tempfile, unittest
from xml.etree import ElementTree as ET

ROOT=pathlib.Path(__file__).resolve().parents[2]
MODELS=ROOT/"Feather/Backend/Storage/Feather.xcdatamodeld"
def contents(name): return ET.parse(MODELS/name/"contents").getroot()

class Contract(unittest.TestCase):
    def test_version_is_strictly_additive(self):
        with (MODELS/".xccurrentversion").open('rb') as f:new=plistlib.load(f)['_XCCurrentVersionName']
        self.assertEqual(new,'FeatherRetirement.xcdatamodel')
        old=contents('Feather.xcdatamodel')
        current=contents(new)
        self.assertEqual([ET.tostring(e).strip() for e in old],
                         [ET.tostring(e).strip() for e in current if e.attrib['name']!='PendingCertificateCleanup'])
        added=current.find("entity[@name='PendingCertificateCleanup']")
        self.assertEqual([(n.attrib['name'],n.attrib.get('attributeType')) for n in added], [('materialID','String')])

    def test_production_paths_do_not_use_wildcard_or_split_commit(self):
        store=(ROOT/'Feather/Backend/Storage/Storage+Certificate.swift').read_text()
        reset=(ROOT/'Feather/Views/Settings/Reset/ResetView.swift').read_text()
        resources=(ROOT/'Feather/Backend/Security/PrivateMaterialStore.swift').read_text()
        outbox=(ROOT/'Feather/Backend/Storage/CertificateRetirement.swift').read_text()
        self.assertIn('retireCertificates(.one(cert.objectID))',store)
        self.assertIn('Storage.shared.retireCertificates(.all)',reset)
        self.assertNotIn('deleteCertificates()',reset)
        self.assertNotIn('clearContext(request: CertificatePair',reset)
        self.assertNotIn('deleteCertificates(_ id:String?',resources)
        self.assertIn('retireCertificates(nil, quiet: true)',store)
        txn=outbox.split('static func commit(')[1].split('static func drain(')[0]
        gc=outbox.split('static func drain(')[1].split('static func schedule(')[0]
        self.assertIn('context.delete(row)',txn)
        self.assertIn('context.save()',txn)
        self.assertNotIn('removeFiles(',txn)
        self.assertLess(gc.index('context.count(for:'),gc.index('try removeFiles(id)'))
        self.assertLess(gc.index('try removeSecret(id)'),gc.index('context.delete(receipt)'))

    def test_stale_metadata_and_signed_relationship_cannot_recreate_credentials(self):
        store=(ROOT/'Feather/Backend/Storage/Storage+Certificate.swift').read_text()
        view=(ROOT/'Feather/Views/Settings/Certificates/CertificatesView.swift').read_text()
        signer=(ROOT/'Feather/Utilities/Handlers/SigningHandler.swift').read_text()
        self.assertIn('self.updateCertificate(cert, .revoked)',store)
        self.assertNotIn('cert.revoked = true',store)
        self.assertIn('Storage.shared.updateCertificate(cert, .nickname',view)
        self.assertNotIn('cert.nickname =',view)
        publish=signer.split('func addToDatabase(validateIdentity:')[1].split('func clean()')[0]
        self.assertLess(publish.index('storage.withLiveCertificate('), publish.index('row.certificate = appCertificate'))
        self.assertIn('try storage.context.save()',publish)

    def test_both_current_signing_entrypoints_recheck_persisted_flag(self):
        for filename in ["Feather/Utilities/FR.swift","Feather/Backend/ExternalRun/ExternalRun.swift"]:
            txt=(ROOT/filename).read_text().split('let validateRecord: @MainActor')[1]
            self.assertIn('try Storage.shared.checkSigningCertificate',txt.split('\n                    try validateRecord()',1)[0])
            self.assertGreaterEqual(txt.count('try validateRecord()'), 2)
        guard=(ROOT/'Feather/Backend/Storage/CertificateRetirement.swift').read_text().split('static func checkSigningRow(')[1].split('enum Edit')[0]
        for part in ('try fresh(container)', 'try live(', 'value(forKey: "revoked")','expires > now'):
            self.assertIn(part,guard)

    def test_real_sqlite_full_rolls_back_database_and_intent(self):
        # Same two statements and commit boundary. Force actual SQLITE_FULL only
        # after the row was marked for deletion, not a boolean-failure mock.
        with tempfile.TemporaryDirectory() as tmp:
            path=pathlib.Path(tmp)/'library.sqlite'
            db=sqlite3.connect(path)
            db.executescript("""
                PRAGMA page_size=1024;
                CREATE TABLE pairs(id TEXT NOT NULL);
                CREATE TABLE intents(id TEXT NOT NULL);
                CREATE TABLE fill(bytes BLOB);
                CREATE TRIGGER force_full AFTER INSERT ON intents BEGIN
                  INSERT INTO fill VALUES(zeroblob(1048576));
                END;
                INSERT INTO pairs VALUES ('synthetic');
            """)
            db.execute('PRAGMA max_page_count='+str(db.execute('PRAGMA page_count').fetchone()[0]))
            with self.assertRaises(sqlite3.OperationalError) as err:
                with db:
                    db.execute('DELETE FROM pairs')
                    db.execute("INSERT INTO intents VALUES ('synthetic')")
            self.assertEqual(err.exception.sqlite_errorcode,sqlite3.SQLITE_FULL)
            db.close();db=sqlite3.connect(path)
            self.assertEqual(db.execute('SELECT * FROM pairs').fetchall(),[('synthetic',)])
            self.assertEqual(db.execute('SELECT * FROM intents').fetchall(),[])
            db.close()

if __name__=="__main__": unittest.main()
