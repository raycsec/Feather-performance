import json,os,pathlib,plistlib,shutil,subprocess,tempfile,unittest
import project,run
P=pathlib.Path
class GateTests(unittest.TestCase):
    def test_reject_skips_wrong_method_wrong_counts(self):
        summary=dict(passedTests=2,failedTests=0,skippedTests=0)
        node={"nodeType":"Test Case","nodeIdentifier":"RecoveryUI/"+run.METHOD+"()","result":"Passed"}
        repairnode={**node,"nodeIdentifier":"RecoveryUI/"+run.REPAIR+"()"}
        tree={"testNodes":[{"children":[node,repairnode]}]}
        run.verify_receipts(summary,tree,run.COUNTS,run.REPAIR_COUNTS)
        for mismatch in [("accepted",2),("rejected",2),("lastAcceptedGeneration",3),("selected",False)]:
            with self.assertRaises(run.Failure):run.verify_receipts(summary,tree,{**run.COUNTS,mismatch[0]:mismatch[1]},run.REPAIR_COUNTS)
        with self.assertRaises(run.Failure):run.verify_receipts({**summary,"skippedTests":1},tree,run.COUNTS,run.REPAIR_COUNTS)
        with self.assertRaises(run.Failure):run.verify_receipts(summary,{"testNodes":[node,node ]},run.COUNTS,run.REPAIR_COUNTS)
        with self.assertRaises(run.Failure):run.verify_receipts(summary,{"testNodes":[{**node,"nodeIdentifier":"RecoveryUI/testOther"} ]},run.COUNTS,run.REPAIR_COUNTS)
        with self.assertRaises(run.Failure):run.verify_receipts(summary,tree,run.COUNTS,{**run.REPAIR_COUNTS,"writes":2})
        with self.assertRaises(run.Failure):run.verify_receipts(summary,tree,run.COUNTS,{**run.REPAIR_COUNTS,"rejectedWrongCredential":0})
    def test_fixture_provenance(self):
        with tempfile.TemporaryDirectory() as d:
            out=P(d);run.fixture(out,shutil.which("openssl"))
            src=out/"private";profile=plistlib.loads((src/"fixture.plist").read_bytes())
            leaf=profile['DeveloperCertificates'][0]
            self.assertEqual(leaf,(src/"fixture.der").read_bytes())
            # This test trusts only this newly generated disposable self-signed fixture.
            verified=subprocess.check_output(["openssl","cms","-verify","-inform","DER","-binary","-in",str(out/"allow.mobileprovision"),
                                              "-CAfile",str(src/"fixture.pem"),"-purpose","any"],stderr=subprocess.DEVNULL)
            self.assertEqual(verified,(src/"fixture.plist").read_bytes())
            pem=subprocess.check_output(["openssl","pkcs12","-in",str(out/"supplied.p12"),"-passin","pass:ui-fixture","-clcerts","-nokeys"],stderr=subprocess.DEVNULL)
            der=subprocess.check_output(["openssl","x509","-outform","DER"],input=pem,stderr=subprocess.DEVNULL)
            self.assertEqual(der,leaf)
    def test_generated_project_wiring(self):
        # Do not claim the fabricated framework here compiled or can be installed.
        with tempfile.TemporaryDirectory() as d:
            d=P(d);root=d/"repo";out=d/"generated";out.mkdir()
            for path in (*project.SWIFT, project.KIT+"/metadata.c",project.KIT+"/PKCS12CertificateSafe.h",project.KIT+"/include/PublicSigningMetadata.h",
                         "Tests/ReviewRecoveryUI/Host.swift","Tests/ReviewRecoveryUI/UI.swift","Feather/Resources/SigningReview.xcstrings"):
                dst=root/path;dst.parent.mkdir(parents=True,exist_ok=True);dst.write_text("// "+path)
            fw=d/"OpenSSL.framework";(fw/"Headers").mkdir(parents=True)
            for n in ["cms.h","evp.h"]:(fw/"Headers"/n).touch()
            for n in ["allow.mobileprovision","supplied.p12"]:(out/n).touch()
            proj=project.project(root,out,fw,True);pbx=plistlib.loads((proj/"project.pbxproj").read_bytes());objs=pbx["objects"]
            targets=[v for v in objs.values() if v["isa"]=="PBXNativeTarget"]
            self.assertEqual({v["productType"] for v in targets},{"com.apple.product-type.application","com.apple.product-type.bundle.ui-testing"})
            a=next(v for v in targets if v["name"]==project.APP)
            refs=[objs[objs[f]["fileRef"]].get("name") for g in a["buildPhases"] for f in objs[g].get("files",[])]
            self.assertEqual(len(refs),len(set(refs))+1) # OpenSSL link and embed.
            for path in project.SWIFT:self.assertIn(P(path).name,refs);self.assertEqual((root/path).read_bytes(),(out/"Sources"/P(path).name).read_bytes())
            self.assertIn("metadata.c",refs);self.assertNotIn("UI.swift",refs);self.assertNotIn("SigningHandler.swift",refs)
            self.assertTrue((proj/"xcshareddata/xcschemes/Recovery.xcscheme").is_file())
if __name__=="__main__":unittest.main()
