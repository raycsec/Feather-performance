"""Rehearse with newly created local Git repositories and in-memory public API shapes. No network, identity or GitHub writes."""
import copy, hashlib, io, json, os, pathlib, plistlib, shutil, subprocess, sys, tempfile, unittest, zipfile
P=pathlib.Path
ROOT=P(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/"Tools/RepositoryBackup"));import backup as b, history as h, public_api as pa
sys.path.insert(0,str(ROOT/"Tests/Integration"));from test_unsigned import fixture,thin
R=h.REPO;U="https://github.com/khcrysalis/IDeviceKit";hashb=lambda x:hashlib.sha256(x).hexdigest()

def own(repo,*args):
    e={"PATH":os.defpath,"HOME":"/nonexistent","GIT_CONFIG_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":os.devnull,
       "GIT_AUTHOR_NAME":"Fixture","GIT_AUTHOR_EMAIL":"test@invalid","GIT_COMMITTER_NAME":"Fixture","GIT_COMMITTER_EMAIL":"test@invalid"}
    return subprocess.check_output(["git","-c","core.hooksPath="+os.devnull,*map(str,args)],cwd=repo,env=e,stderr=subprocess.PIPE).decode().strip()

def store_ipa(signed=False):
    base=fixture(thin(signed),thin());out=io.BytesIO()
    with zipfile.ZipFile(base) as a,zipfile.ZipFile(out,"w") as z:
        for item in a.infolist():
            v=a.read(item)
            if item.filename.endswith("Info.plist"):
                x=plistlib.loads(v);x["CFBundleIdentifier"]=x["CFBundleIdentifier"].replace("org.test","com.raysec.feather");x["CFBundleShortVersionString"]="2.11.0";v=plistlib.dumps(x)
            z.writestr(item,v)
    return out.getvalue()

class Fake:
    def __init__(self,sha,ipa=None):
        self.sha=sha;ipa=store_ipa() if ipa is None else ipa;self.tag="feather-unsigned-"+sha[:12];self.releases=[dict(id=10,tag_name=self.tag,name="Public fixture",target_commitish=sha,draft=False,prerelease=True,published_at="2026-01-01",body="Public text")]
        name=f"Feather-{sha[:12]}-unsigned.ipa";checksum=(hashb(ipa)+"  "+name+"\n").encode()
        def asset(id,name,v):return dict(id=id,name=name,label=None,digest="sha256:"+hashb(v),size=len(v),state="uploaded",content_type="application/octet-stream")
        self.assets=[asset(11,name,ipa),asset(12,"SHA256SUMS",checksum)]
        manifest=dict(source_commit=sha,ipa_bytes=len(ipa),sha256=hashb(ipa),signing="unsigned",signed_entitlements_present=False,apple_signature_display="not signed at all")
        stream=io.BytesIO()
        with zipfile.ZipFile(stream,"w") as z:
            z.writestr("Feather-unsigned.ipa",ipa);z.writestr("Feather-unsigned.verification.json",json.dumps(manifest))
        az=stream.getvalue();self.files={"/releases/assets/11":ipa,"/releases/assets/12":checksum,"/actions/artifacts/22/zip":az}
        self.artifacts=[dict(id=22,name="Feather-unsigned",size_in_bytes=len(az),digest="sha256:"+hashb(az),expired=False,workflow_run={"id":33,"head_sha":sha})]
        self.runs=[dict(id=33,head_sha=sha,head_branch="work/performance-background",head_repository={"full_name":R},path=".github/workflows/feather-performance.yml",status="completed",conclusion="success",run_attempt=1)]
        self.jobs=[dict(id=i,name=n,status="completed",conclusion="success",head_sha=sha) for i,n in enumerate(("portable","ios"))]
        self.rows={"/issues?state=all":[dict(id=50,number=1,state="open",body="reviewed issue",title="Fixture",user={"email":"must-not-export@example.invalid"})],
                   "/issues/comments":[dict(id=51,body="reviewed comment",issue_url="https://api.github.com/repos/"+R+"/issues/1",user={"login":"unexported"})],
                   "/pulls?state=all":[dict(id=52,number=2,head={"sha":sha,"ref":"review"},base={"sha":sha,"ref":"main"},body="")],
                   "/pulls/2/reviews":[dict(id=53,state="APPROVED",body="reviewed")],"/rulesets?includes_parents=true":[{"id":7}]}
        self.blob_reads=[];self.count=0;self.drift=False
    def one(self,path):
        if path=="":return dict(full_name=R,id=123,private=False,visibility="public",fork=True,size=2,default_branch="main",parent={"id":7,"full_name":"old/upstream"})
        if path=="/actions/runs/33":return self.runs[0]
        if path=="/releases/tags/"+self.tag:return self.releases[0]
        if path=="/rulesets/7":return {"id":7,"name":"fixture","bypass_actors":[],"rules":[]}
        raise AssertionError(path)
    def pages(self,path,wrapper=None):
        if path=="/actions/runs":
            self.count+=1
            if self.drift and self.count>1:self.runs[0]["status"]="in_progress"
            return copy.deepcopy(self.runs)
        if path=="/actions/runs/33/attempts/1/jobs":return self.jobs
        if path=="/releases":return self.releases
        if path=="/releases/10/assets":return self.assets
        if path=="/actions/artifacts":return self.artifacts
        return self.rows.get(path,[])
    def blob(self,path):
        self.blob_reads.append(path);yield self.files[path]

class Rehearsal(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.addCleanup(self.tmp.cleanup);self.t=P(self.tmp.name)
        self.source=self.t/"local-public-fixture";self.dep=self.t/"local-inert-dep";self.cache=self.t/"approved-cache";self.cache.mkdir()
        for p in (self.source,self.dep):
            p.mkdir();own(p,"init","-q","-b","main");(p/"LICENSE").write_text("Synthetic license notice");own(p,"add","LICENSE");own(p,"commit","-qm","initial")
        self.pin=own(self.dep,"rev-parse","HEAD")
        self.lfs=b"synthetic external bytes";(self.cache/("lfs-"+hashb(self.lfs))).write_bytes(self.lfs)
        (self.source/".gitmodules").write_text('[submodule "Only"]\n path = Dep\n url = '+U+'\n')
        (self.source/"Package.resolved").write_text(json.dumps({"version":2,"pins":[{"location":U+".git","state":{"revision":self.pin}}]}))
        (self.source/"resource").write_text("version https://git-lfs.github.com/spec/v1\noid sha256:"+hashb(self.lfs)+"\nsize "+str(len(self.lfs))+"\n")
        own(self.source,"add",".");own(self.source,"update-index","--add","--cacheinfo","160000",self.pin,"Dep");own(self.source,"commit","-qm","public project")
        self.sha=own(self.source,"rev-parse","HEAD");self.api=Fake(self.sha);own(self.source,"tag","-a",self.api.tag,"-m","tag fixture")
        own(self.source,"update-ref","refs/pull/2/head",self.sha);own(self.source,"branch","other",self.sha+"^")
        self.uri=h.plain_url(U);own(self.t,"clone","--quiet","--bare",self.dep,self.cache/("dependency-"+hashb(self.uri.encode())+".git"))
        a=self.api.artifacts[0]
        self.plan={"repository":R,"repository_id":123,"public_history_and_contributor_metadata_reviewed":True,"approved_refs_sha256":h.checksum(h.advertised(self.source)),
                   "p9":{"run":33,"sha":self.sha,"tag":self.api.tag,"ipa_sha256":self.api.assets[0]["digest"][7:],"version":"2.11.0"},
                   "text_approvals":{k:hashb(v.encode()) for k,v in {"release:10:body":"Public text","issue:50:body":"reviewed issue","issue:50:title":"Fixture","comment:51:body":"reviewed comment","review:53:body":"reviewed"}.items()},
                   "release_assets":{str(x["id"]):{"name":x["name"],"bytes":x["size"],"sha256":x["digest"][7:],"reviewed_public_unsigned":True} for x in self.api.assets},
                   "critical_evidence":{"22":{"name":a["name"],"bytes":a["size_in_bytes"],"run":33,"sha":self.sha,"sha256":a["digest"][7:],"reviewed_public":True}},
                   "dependencies":{self.uri:{"reviewed_pins":[self.pin]}},"reviewed_lfs":[hashb(self.lfs)]}
    def go(self):
        self.out=b.private_dir(self.t/"backup");self.work=self.t/"work";self.work.mkdir()
        return b.snapshot(self.api,self.plan,self.out,self.source,self.work,self.cache,minimum_free=False)
    def test_full_copy_and_fresh_reconstruction(self):
        status,seal=self.go();self.assertEqual(status,"RESTORE_REHEARSED_MANUAL_DECISION_REQUIRED")
        target=self.t/"offline-restore";self.assertEqual(b.verify_saved(self.out,seal,target),status)
        self.assertEqual(h.state(target/"source.git"),h.state(self.source));self.assertEqual(own(target/"source.git","rev-parse",self.api.tag+"^{commit}"),self.sha)
        self.assertEqual(own(target/"source.git","show","HEAD:LICENSE"),"Synthetic license notice")
        self.assertEqual(own(target/(hashb(self.uri.encode())+".git"),"rev-parse",self.pin+"^{commit}"),self.pin)
        self.assertEqual((self.out/"lfs"/hashb(self.lfs)).read_bytes(),self.lfs)
        used=(self.out/"metadata.json").read_text();self.assertIn("reviewed comment",used);self.assertNotIn("unexported",used);self.assertNotIn("must-not-export",used)
        self.assertEqual((self.out/"release-assets/11").read_bytes(),self.api.files["/releases/assets/11"])
        self.assertEqual((target/"releases/10/notes.md").read_text(),"Public text")
        self.assertEqual((target/"releases/10/assets"/self.api.assets[0]["name"]).read_bytes(),self.api.files["/releases/assets/11"])
        self.assertEqual((target/"ci-evidence/22.zip").read_bytes(),self.api.files["/actions/artifacts/22/zip"])
        with self.assertRaises(FileExistsError):b.verify_saved(self.out,seal,target)
    def test_one_byte_or_unlisted_file_detected(self):
        _,seal=self.go();x=self.out/"ci-evidence/MANIFEST.json";x.write_text("not indexed")
        with self.assertRaises(ValueError):b.verify_saved(self.out,seal)
        x.unlink();(self.out/"release-assets/11").write_bytes(b"changed")
        with self.assertRaises(ValueError):b.verify_saved(self.out,seal)
    def test_active_ci_blocks_even_if_p9_finished(self):
        self.api.runs.append({"id":44,"status":"queued"})
        with self.assertRaisesRegex(ValueError,"non-terminal"):self.go()
        self.assertFalse(self.api.blob_reads)
    def test_new_active_ci_during_copy_blocks(self):
        self.api.drift=True
        with self.assertRaisesRegex(ValueError,"non-terminal"):self.go()
        self.assertFalse((self.out/"MANIFEST.json").exists())
    def test_p9_not_public(self):
        self.api.releases[0]["draft"]=True
        with self.assertRaisesRegex(ValueError,"not a published"):self.go()
        self.assertFalse(self.api.blob_reads)
    def test_refs_changed_since_review(self):
        own(self.source,"branch","unexpected")
        with self.assertRaisesRegex(ValueError,"reviewed state"):self.go()
        self.assertFalse(self.api.blob_reads)
    def test_expired_critical_artifact_and_missing_dep(self):
        self.api.artifacts[0]["expired"]=True;self.plan["dependencies"]={}
        st,seal=self.go();self.assertEqual(st,"BLOCKED_KNOWN_GAPS")
        reasons=json.loads((self.out/"limitations.json").read_text())["gaps"]
        self.assertIn("critical-evidence-expired:22",reasons);self.assertTrue(any("missing-reviewed" in x for x in reasons))
    def test_expired_outer_artifact_requires_exact_independent_copy(self):
        self.api.artifacts[0]["expired"]=True
        (self.cache/"artifact-22.zip").write_bytes(self.api.files["/actions/artifacts/22/zip"])
        status,seal=self.go();self.assertEqual(status,"RESTORE_REHEARSED_MANUAL_DECISION_REQUIRED");self.assertNotIn("/actions/artifacts/22/zip",self.api.blob_reads)
    def test_nonmatching_transfer_not_retained(self):
        self.api.files["/releases/assets/11"]=b"x"*self.api.assets[0]["size"]
        with self.assertRaisesRegex(ValueError,"truncated"):self.go()
        self.assertFalse((self.out/"release-assets/11").exists())
    def test_approved_note_is_still_screened(self):
        bad="-----BEGIN PRIVATE KEY----- synthetic test only"
        self.api.releases[0]["body"]=bad;self.plan["text_approvals"]["release:10:body"]=hashb(bad.encode())
        with self.assertRaisesRegex(ValueError,"sensitive"):self.go()
        self.assertFalse(self.api.blob_reads)
    def test_unapproved_text_omitted_and_flagged(self):
        self.plan["text_approvals"].pop("comment:51:body")
        status,seal=self.go();self.assertEqual(status,"BLOCKED_KNOWN_GAPS")
        data=json.loads((self.out/"metadata.json").read_bytes());self.assertNotIn("body",data["comments"][0]);self.assertIn("body_sha256",data["comments"][0])
    def test_nonunsigned_is_rejected(self):
        file=self.t/"not-clear"
        file.write_bytes(store_ipa(True))
        with self.assertRaises(ValueError):b.verify_ipa(file,unsigned=True)
    def test_tag_cannot_be_substituted_by_same_name(self):
        own(self.source,"tag","-f",self.api.tag,self.sha+"^")
        self.plan["approved_refs_sha256"]=h.checksum(h.advertised(self.source))
        with self.assertRaisesRegex(ValueError,"not exact commit"):self.go()
        self.assertFalse(self.api.blob_reads)
    def test_p9_metadata_only_waiver_cannot_weaken_the_gate(self):
        self.plan["critical_evidence"]={};self.plan["accepted_metadata_only"]={"22":"superseded-noncritical-output"}
        status,_=self.go();self.assertEqual(status,"BLOCKED_KNOWN_GAPS")
    def test_catalog_pagination_requires_every_item(self):
        one=pa.PublicAPI();ids=list(range(101))
        one.one=lambda path: {"total_count":101,"artifacts":[{"id":n} for n in (ids[:100] if path.endswith("page=1") else ids[100:])]}
        self.assertEqual(len(one.pages("/actions/artifacts","artifacts")),101)
        one.one=lambda path:{"total_count":101,"artifacts":[]}
        with self.assertRaisesRegex(ValueError,"count mismatch"):one.pages("/actions/artifacts","artifacts")
    def test_callbacks_can_never_supply_another_repo_or_private_endpoint(self):
        for path,binary in [("/../other/fork",False),("/actions/secrets",True),("/git/refs",False),
                            ("/releases?private=true",False),("/releases/1/assets",True),
                            ("/branches/%2E%2E/protection",False),("/actions/artifacts/2/zip",False)]:
            with self.subTest(path=path),self.assertRaises(ValueError):pa.approved_route(path,binary)
        pa.approved_route("/branches/work%2Fperformance-background/protection",False)
    def test_changed_ci_outer_valid_but_wrong_p9_payload_refused(self):
        v=io.BytesIO()
        with zipfile.ZipFile(v,"w") as z:
            z.writestr("Feather-unsigned.ipa",self.api.files["/releases/assets/11"])
            z.writestr("Feather-unsigned.verification.json",json.dumps({"source_commit":"a"*40}))
        val=v.getvalue();self.api.files["/actions/artifacts/22/zip"]=val
        self.api.artifacts[0].update(size_in_bytes=len(val),digest="sha256:"+hashb(val))
        self.plan["critical_evidence"]["22"].update(bytes=len(val),sha256=hashb(val))
        with self.assertRaisesRegex(ValueError,"not the same unsigned released product"):self.go()
        self.assertFalse((self.out/"ci-evidence/22.zip").exists())
    def test_credential_named_git_blob_stops_before_durable_source_bundle(self):
        (self.source/"dummy.p12").write_bytes(b"inert synthetic filename test, not a credential")
        own(self.source,"add","dummy.p12");own(self.source,"commit","-qm","inert file name")
        self.plan["approved_refs_sha256"]=h.checksum(h.advertised(self.source))
        with self.assertRaisesRegex(ValueError,"credential-shaped"):self.go()
        self.assertFalse((self.out/"source.bundle").exists())
        self.assertFalse(self.api.blob_reads)
    def test_nonapproved_cdn_origin_never_contacted(self):
        from unittest.mock import patch
        calls=[]
        class Reply:
            status=302
            def getheader(self,name,default=None):
                return "https://outside.invalid/private?sig=do-not-record" if name=="Location" else default
        class Connection:
            def __init__(self,host,**_):calls.append(host)
            def request(self,method,path,headers):
                self.method=method;assert method=="GET" and "Authorization" not in headers and "Cookie" not in headers
            def getresponse(self):return Reply()
            def close(self):pass
        with patch.object(pa.http.client,"HTTPSConnection",Connection),self.assertRaisesRegex(ValueError,"unapproved data origin"):
            list(pa.PublicAPI().blob("/releases/assets/123"))
        self.assertEqual(calls,["api.github.com"])
    def test_unusual_noncommit_ref_must_be_reviewed_instead_of_silently_persisted(self):
        blob=own(self.source,"rev-parse","HEAD:LICENSE")
        own(self.source,"update-ref","refs/notes/raw-public-blob",blob)
        self.plan["approved_refs_sha256"]=h.checksum(h.advertised(self.source))
        with self.assertRaisesRegex(ValueError,"does not peel"):self.go()
        self.assertFalse((self.out/"source.bundle").exists())
    def test_all_credential_groups_are_excluded_from_policy_dump(self):
        a=self.api;old=a.one
        a.rows["/branches"]=[{"name":"main","protected":True,"commit":{"sha":self.sha}}]
        a.one=lambda path: ({"required_pull_request_reviews":{"dismissal_restrictions":{"teams":["not-exported"]},"required_approving_review_count":2}} if path=="/branches/main/protection" else old(path))
        missing=set();meta,sha=pa.gather(a,self.plan["text_approvals"],33,missing.add)
        self.assertIn("branch-actor-restrictions-not-exported:main",missing)
        self.assertNotIn("not-exported",json.dumps(meta))
        self.assertEqual(meta["branches"][0]["protection"]["required_pull_request_reviews"]["required_approving_review_count"],2)
    def test_only_get_no_auth_and_private_api_rejected_before_io(self):
        a=pa.PublicAPI()
        for ep in ["/actions/secrets","/actions/variables/ANY","/deployments/1/logs","/hooks"]:
            with self.assertRaisesRegex(ValueError,"excluded"):a.one(ep)

if __name__=="__main__":unittest.main()
