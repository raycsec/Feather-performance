"""Shape and provenance negatives only; cannot substitute for the actual Apple migration."""
import hashlib,json,pathlib,plistlib,tempfile,unittest,zipfile
from ipa import MODELS,ROOT,inspect
class ProductTests(unittest.TestCase):
    def test_prior_hashes_and_active_version_required(self):
        old={k:bytes.fromhex(v) for k,v in json.loads((ROOT/'Tests/ProductPersistence/old-model.json').read_text())['entityVersionHashes'].items()}
        new={**old,'PendingCertificateCleanup':bytes([71])*32}
        def examine(mode):
            with tempfile.TemporaryDirectory() as t:
                r=pathlib.Path(t);ipa=r/'controlled.zip';proof=r/'proof'
                info={'NSManagedObjectModel_CurrentVersionName':'Feather' if mode=='legacy' else 'FeatherRetirement','NSManagedObjectModel_VersionHashes':{'Feather':old,'FeatherRetirement':(new if mode!='changed' else {**new,'Signed':bytes(32)})}}
                with zipfile.ZipFile(ipa,'w') as z:
                    z.writestr(MODELS+'Feather.mom',b'synthetic-not-a-model')
                    if mode!='missing':z.writestr(MODELS+'FeatherRetirement.mom',b'synthetic-not-a-model')
                    z.writestr(MODELS+'VersionInfo.plist',plistlib.dumps(info))
                sha=hashlib.sha256(ipa.read_bytes()).hexdigest();proof.write_text(json.dumps({'source_commit':'fixture','signing':'unsigned','ipa_bytes':ipa.stat().st_size,'sha256':sha if mode!='wrong' else '0'*64}))
                inspect(ipa,proof,'fixture',r)
        examine('structure-only')
        for mode in ['legacy','missing','changed','wrong']:
            with self.subTest(mode=mode),self.assertRaises(ValueError):examine(mode)
if __name__=='__main__':unittest.main()
