"""Portable fixture/receipt contract checks only; never a substitute for an Apple XCTest run."""
import hashlib, json, os, pathlib, plistlib, subprocess, sys, tempfile, unittest, uuid, zipfile

HERE=pathlib.Path(__file__).resolve().parent
def digest(p): return hashlib.sha256(p.read_bytes()).hexdigest()

class Seed(unittest.TestCase):
    def setUp(self):
        temp=tempfile.TemporaryDirectory(); self.addCleanup(temp.cleanup)
        self.root=pathlib.Path(temp.name); self.container=self.root/"container"; (self.container/"Documents").mkdir(parents=True)
        self.contract=self.root/"env.json"
    def runseed(self, mode, env=None, ok=True):
        proc=subprocess.run([sys.executable,"-B",HERE/"seed.py",mode,self.container,self.contract],env={**os.environ,**(env or {})},
                            capture_output=True,text=True)
        self.assertEqual(proc.returncode==0,ok,proc.stderr)
    def test_seed_and_post_import_digest(self):
        # This is only a source-copy/fixture harness test, not a real signed or unsigned product run.
        self.runseed("synthetic")
        synthetic=pathlib.Path(json.loads(self.contract.read_bytes())["FEATHER_SMOKE_DOCUMENT"])
        source=self.root/"device-data.ipa"; source.write_bytes(synthetic.read_bytes())
        sha=digest(source)
        env=dict(FEATHER_TEST_UNSIGNED_IPA=str(source),FEATHER_TEST_UNSIGNED_SHA256=sha)
        self.runseed("frozen",{**env,"FEATHER_TEST_UNSIGNED_SHA256":"0"*64},ok=False)
        self.runseed("frozen",env)
        e=json.loads(self.contract.read_bytes()); copied=pathlib.Path(e["FEATHER_SMOKE_FROZEN"])
        self.assertEqual(copied.suffix,".ZIP"); self.assertEqual(digest(copied),sha)
        with zipfile.ZipFile(e["FEATHER_SMOKE_MULTI"]) as z:
            infos=[plistlib.loads(z.read(p)) for p in z.namelist() if p.endswith("/Info.plist")]
            self.assertEqual(len({d["CFBundleIdentifier"] for d in infos}),2)
        with zipfile.ZipFile(e["FEATHER_SMOKE_BAD"]) as z:
            self.assertTrue(z.testzip().endswith("/Resource.txt"))
        self.runseed("verify",ok=False)
        n=source.stat().st_size
        record=self.container/"Library/Application Support/FeatherOriginalImportIndex-v1/records"/f"{sha}-{n}.json"
        record.parent.mkdir(parents=True)
        receipt={"schema":1,"original":{"byteCount":n,"sha256":"f"*64},"manifestSHA256":"a"*64,"versionID":str(uuid.uuid4())}
        record.write_text(json.dumps(receipt)); self.runseed("verify",ok=False)
        receipt["original"]["sha256"]=sha; record.write_text(json.dumps(receipt))
        self.runseed("verify")
        copied.chmod(0o600); copied.write_bytes(b'changed')
        self.runseed("verify",ok=False)

if __name__=="__main__":unittest.main(verbosity=2)
