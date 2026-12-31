"""Local workflow-publisher tests. No tokens or network calls."""
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("prerelease", ROOT/"Scripts/publish-unsigned-prerelease.py")
pub = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pub)
from test_unsigned import thin, fixture

SHA = "f"*40
TAG = "feather-unsigned-" + SHA[:12]

class Fake:
    def __init__(self):
        self.ref = self.release = None
        self.assets, self.writes = [], []
        self.bad_digest = False
        self.wrong_run = False
        self.fail_gate = None
        self.calls = []
    def call(self, method, path, payload=None, *, upload=False):
        self.calls.append((method,path))
        if method!="GET": self.writes.append((method,path,payload))
        if path == "/actions/runs/23":
            return dict(id=23,event="push",head_sha=SHA,head_branch=pub.BRANCH,
                        head_repository={"full_name":"other/fork" if self.wrong_run else pub.REPO,"private":False},
                        repository={"full_name":pub.REPO},path=pub.WORKFLOW)
        if path.startswith("/actions/runs/23/jobs"):
            return dict(total_count=2,jobs=[dict(name=n,head_sha=SHA,status="completed",conclusion="failure" if n==self.fail_gate else "success") for n in ["portable","ios"]])
        if path == "/git/ref/tags/"+TAG:
            if self.ref is None:raise pub.APIError(method,path,404)
            return {"ref":"refs/tags/"+TAG,"object":{"type":"commit","sha":self.ref}}
        if path=="/git/refs":
            assert self.ref is None and payload=={"ref":"refs/tags/"+TAG,"sha":SHA}; self.ref=SHA; return {}
        if path=="/releases/tags/"+TAG:
            if self.release is None:raise pub.APIError(method,path,404)
            return self.release.copy()
        if path=="/releases":
            assert self.release is None and payload["draft"] and payload["prerelease"] and payload["make_latest"]=="false"
            self.release=dict(payload,id=31);return self.release.copy()
        if path.startswith("/releases/31/assets?name="):
            assert self.release["draft"] and method=="POST" and upload
            self.assets.append(dict(name=path.split("=")[1],state="uploaded",size=payload.stat().st_size,
                                    digest="sha256:" + ("0"*64 if self.bad_digest else pub.hfile(payload))))
            return self.assets[-1].copy()
        if path=="/releases/31/assets?per_page=100":return list(self.assets)
        if path=="/releases/31":
            if method=="PATCH":
                assert payload=={"draft":False,"prerelease":True,"make_latest":"false"}
                self.release.update(payload)
            return self.release.copy()
        raise AssertionError((method,path))

class TestPublish(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.base=Path(self.tmp.name)
        self.src=self.base/"input";self.src.mkdir();self.api=Fake()
    def make_input(self, encoded=False, extra=None, who="com.raysec.feather"):
        ipa=self.src/"Feather-unsigned.ipa"
        raw=fixture(thin(encoded),thin(),extras=[] if not extra else [(extra,b"synthetic-only")])
        with zipfile.ZipFile(raw) as src,zipfile.ZipFile(ipa,"w") as dst:
            for i in src.infolist():
                data=src.read(i)
                if i.filename.endswith("Info.plist"):
                    info=plistlib.loads(data)
                    info["CFBundleIdentifier"]=info["CFBundleIdentifier"].replace("org.test",who)
                    data=plistlib.dumps(info)
                dst.writestr(i,data)
        h=pub.hfile(ipa)
        (self.src/"Feather-unsigned.ipa.sha256").write_text(h+"  Feather-unsigned.ipa\n")
        try: report=pub.verify(ipa,unsigned=True)
        except ValueError: report={}
        report.update(source_commit=SHA,sha256=h,ipa_bytes=ipa.stat().st_size,signed_entitlements_present=False,
                      apple_signature_display="not signed at all",verified_resource_and_section_inventory=True)
        (self.src/"Feather-unsigned.verification.json").write_text(json.dumps(report))
    def files(self):return pub.checked_inputs(self.src,self.base/"public",SHA)
    def test_publish_and_idempotence_through_real_ipa_validator(self):
        self.make_input();pub.check_run(self.api,SHA,23);files=self.files()
        self.assertEqual(pub.publish(self.api,SHA,23,files),(TAG,True)); n=len(self.api.writes)
        self.assertEqual(pub.publish(self.api,SHA,23,files),(TAG,False));self.assertEqual(len(self.api.writes),n)
        self.assertEqual(set(files),{"SHA256SUMS","Feather-"+SHA[:12]+"-unsigned.ipa"})
        self.assertNotIn("verification.json",self.api.release["body"])
        self.assertIn("not an upstream stable release", self.api.release["body"])
    def test_no_signed_profile_or_wrong_product(self):
        for kw in [dict(encoded=True),dict(extra="Payload/Feather.app/embedded.mobileprovision"),dict(who="other.app")]:
            with self.subTest(kw=kw):
                self.make_input(**kw)
                with self.assertRaises(ValueError):self.files()
    def test_other_sha_or_unsigned_report_fails(self):
        self.make_input()
        r=self.src/"Feather-unsigned.verification.json"; old=json.loads(r.read_text())
        for patch in [dict(source_commit="1"*40),dict(sha256="2"*64),dict(ipa_bytes=1),dict(signed_entitlements_present=True)]:
            r.write_text(json.dumps(dict(old,**patch)))
            with self.assertRaises(ValueError):self.files()
    def test_untrusted_side_assets_and_wrong_checksum(self):
        self.make_input()
        self.src.joinpath("private.p12").write_text("dummy")
        with self.assertRaises(ValueError):self.files()
        self.src.joinpath("private.p12").unlink();self.src.joinpath("Feather-unsigned.ipa.sha256").write_text("bad")
        with self.assertRaises(ValueError):self.files()
    def test_existing_reserved_or_wrong_tag_never_modified(self):
        self.make_input();files=self.files()
        for sha in [SHA, "e"*40]:
            self.api.ref=sha
            with self.assertRaises(ValueError):pub.publish(self.api,SHA,23,files)
            self.assertFalse(self.api.writes)
    def test_branch_hint_cannot_override_actual_tag(self):
        self.make_input();files=self.files();pub.publish(self.api,SHA,23,files)
        self.api.release["target_commitish"]="main";self.api.writes.clear()
        self.assertEqual(pub.publish(self.api,SHA,23,files),(TAG,False))
        self.api.ref="e"*40
        with self.assertRaises(ValueError):pub.publish(self.api,SHA,23,files)
        self.assertFalse(self.api.writes)
    def test_duplicate_wrong_published_asset_is_not_replaced(self):
        self.make_input();files=self.files();pub.publish(self.api,SHA,23,files)
        self.api.assets.append(self.api.assets[0]);self.api.writes.clear()
        with self.assertRaises(ValueError):pub.publish(self.api,SHA,23,files)
        self.assertFalse(self.api.writes)
    def test_mismatched_upload_leaves_draft_unpublished(self):
        self.make_input();self.api.bad_digest=True;files=self.files()
        with self.assertRaises(ValueError):pub.publish(self.api,SHA,23,files)
        self.assertTrue(self.api.release["draft"]);self.assertFalse(any(w[0]=="PATCH" for w in self.api.writes))
        self.api.writes.clear()
        with self.assertRaises(ValueError):pub.publish(self.api,SHA,23,files)
        self.assertFalse(self.api.writes)
    def test_run_gate_and_event(self):
        self.api.fail_gate="ios"
        with self.assertRaises(ValueError):pub.check_run(self.api,SHA,23)
        self.api.fail_gate=None;self.api.wrong_run=True
        with self.assertRaises(ValueError):pub.check_run(self.api,SHA,23)
        self.assertFalse(self.api.writes)
        env=dict(GITHUB_ACTIONS="true",GITHUB_REPOSITORY=pub.REPO,GITHUB_EVENT_NAME="push",
                 GITHUB_REF="refs/heads/"+pub.BRANCH,GITHUB_SHA=SHA,GITHUB_RUN_ID="23")
        event=dict(repository=dict(full_name=pub.REPO,visibility="public",private=False),ref=env["GITHUB_REF"],
                   deleted=False,after=SHA,head_commit=dict(id=SHA,message="[ci-ready] Build"))
        pub.check_event(env,event,SHA,23)
        for e,v in [(dict(env,GITHUB_EVENT_NAME="pull_request"),event),(dict(env,GITHUB_REF="refs/heads/main"),event),
                    (env,dict(event,head_commit=dict(id=SHA,message="docs only"))),(env,dict(event,deleted=True))]:
            with self.assertRaises(ValueError):pub.check_event(e,v,SHA,23)
        self.assertFalse(self.api.writes)

if __name__=="__main__":unittest.main()
