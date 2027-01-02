"""Provider/admission tests with explicit synthetic observations, never Apple proof."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

D=Path(__file__).resolve().parent/"P14"
sys.path.insert(0,str(D))
import circle_once as circle
import exact_evidence as ev
import runtime273 as rt
sys.path.pop(0)

H="0123456789abcdef"*2+"01234567"
U="b56cdb19-6c0e-42ca-ab98-3e4851a3b881"
C={"CIRCLECI":"true","CIRCLE_PROJECT_USERNAME":"Circle org display","CIRCLE_PROJECT_REPONAME":"Circle project display",
   "P14_REPO_OWNER":"raycsec","P14_REPO_NAME":"Feather-performance",
   "CIRCLE_BRANCH":ev.CIRCLE_BRANCH,"CIRCLE_JOB":"p14-files","CIRCLE_SHA1":H,"CIRCLE_BUILD_NUM":"9",
   "P14_APPROVED_SHA":H,"P14_APPROVED_BUILD":"9","P14_PIPELINE_ID":U,"CIRCLE_WORKFLOW_ID":U,
   "CIRCLE_WORKFLOW_JOB_ID":U,"CIRCLE_PROJECT_ID":ev.CIRCLE_PROJECT,"DEVELOPER_DIR":ev.CIRCLE_DEV,
   "P14_ALLOW_RUNTIME_INSTALL":"0","P14_EXACT_RUNTIME":"1"}
REG={"identifier":ev.RUNTIME,"version":"27.3","isAvailable":True,"buildversion":"24C64"}
def volumes(space):
    return dict.fromkeys(("workspace","runnerTemp","developerLibrary","homeLibrary"),space)
class CircleOnce(unittest.TestCase):
    def test_real_provider_fields_without_gh_impersonation(self):
        ctx=ev.context(C)
        self.assertEqual(ctx["source"],H);self.assertEqual(ctx["buildNumber"],"9")
        self.assertEqual(ctx["provider"],"circleci");self.assertEqual(ctx["workflowID"],U)
        self.assertNotIn("attempt",ctx);self.assertNotIn("runID",ctx)
        self.assertEqual(ev.work_temp(C),ev.CIRCLE_TEMP)

    def test_foreign_or_duplicate_context_rejected(self):
        for key,value in [("P14_REPO_NAME","other"),("P14_REPO_OWNER","other"),("CIRCLE_PROJECT_ID",U),
                          ("CIRCLE_JOB","other"),("CIRCLE_BRANCH","main"),("CIRCLE_TAG","v1"),
                          ("CIRCLE_SHA1","f"*40),("P14_APPROVED_BUILD","318"),("CIRCLE_BUILD_NUM","318"),
                          ("P14_PIPELINE_ID","1"),("CIRCLE_WORKFLOW_ID","bad"),("CIRCLE_PROJECT_ID",""),
                          ("CIRCLE_WORKFLOW_JOB_ID",""),("GITHUB_SHA",H),("GITHUB_RUN_ID","123")]:
            with self.subTest(key=key),self.assertRaises(ev.EvidenceError): ev.context(dict(C,**{key:value}))

    def test_exact_registration_tied_to_same_circle_job(self):
        ctx=ev.context(C)
        r=dict(ctx,observedRuntime=REG,architecture="arm64",xcode="Xcode 27.3\nBuild version 27C47",
               simulatorSDK="27.3",result="installed-and-verified")
        self.assertEqual(ev.registered(r,ctx),REG)
        for k in ctx:
            with self.subTest(k=k),self.assertRaises(ev.EvidenceError): ev.registered(dict(r,**{k:"other"}),ctx)

    def test_circle_admission_reads_actual_observation_no_download_even_with_headroom(self):
        for state in ([],[REG],[dict(REG,buildversion="24C63")]):
            with tempfile.TemporaryDirectory() as name:
                base=Path(name);out=base/"P14-runtime.json";calls=[]
                def command(args,*_):
                    calls.append(tuple(args))
                    return {"xcodebuild -version":"Xcode 27.3\nBuild version 27C47",
                            "xcrun --sdk iphonesimulator --show-sdk-version":"27.3",
                            "xcrun simctl list runtimes --json":json.dumps({"runtimes":state})}[" ".join(args)]
                with patch.dict(os.environ,C,clear=True),patch.object(rt.ev,"CIRCLE_TEMP",base),patch.object(rt,"command",command),patch.object(rt.platform,"system",lambda:"Darwin"),patch.object(rt.platform,"machine",lambda:"arm64"),patch.object(rt.ev,"volume_free",lambda:volumes(60*rt.GIB)):
                    if state==[REG]: rt.execute(out)
                    else:
                        with self.assertRaises((rt.AdmissionError,rt.ev.EvidenceError)): rt.execute(out)
                r=json.loads(out.read_bytes());self.assertEqual(r["provider"],"circleci")
                self.assertEqual(len(calls),3);self.assertNotIn("downloadPlatform",str(calls))
                self.assertEqual(r["result"],"installed-and-verified" if state==[REG] else "not-admitted")
                if state in ([],[REG]):
                    self.assertEqual((r["downloadAttempts"],r["importAttempts"]),(0,0))
    def test_reject_install_override_before_any_child_command(self):
        with patch.dict(os.environ,dict(C,P14_ALLOW_RUNTIME_INSTALL="1"),clear=True),patch.object(rt,"command",side_effect=AssertionError):
            with self.assertRaisesRegex(rt.AdmissionError,"preinstalled-only"):rt.execute(rt.ev.CIRCLE_TEMP/"P14-runtime.json")
    def test_real_cli_refuses_non_circle_and_wrong_job(self):
        for env,needle in (({},"manual-circle-only"),(dict(C,CIRCLE_BUILD_NUM="318"),"unapproved-circle")):
            a=subprocess.run([sys.executable,"-B",str(D/"circle_once.py")],env=dict(env,PATH=os.environ["PATH"]),
                             stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
            self.assertNotEqual(a.returncode,0);self.assertIn(needle,a.stdout)
    def test_preinstalled_too_small_still_stops(self):
        with self.assertRaisesRegex(rt.AdmissionError,"insufficient-space-to-test"):
            rt.choose_download(True,12*rt.GIB-1,False)
    def test_adapter_invokes_original_gate_once_after_admission_not_a_replacement(self):
        # Test doubles witness the ordering and parameters only, not native success.
        with tempfile.TemporaryDirectory() as name:
            b=Path(name);(b/'start').write_text(str(circle.time.monotonic()));events=[]
            def fake_git(args,**kw):return H if args[-1]=='HEAD' else circle.PARENT
            def native(derived,out,**kw):
                events.append(("native",derived,out,kw))
            with patch.dict(os.environ,C,clear=True),patch.object(circle,"BASE",b), \
                    patch.object(circle.rt,"execute",side_effect=lambda p:events.append(("admit",p))), \
                    patch.object(circle.subprocess,"check_output",side_effect=fake_git), \
                    patch.object(circle.subprocess,"run",side_effect=lambda args,**kw:events.append(("command",args))), \
                    patch.object(circle.runpy,"run_path",return_value={"run":native}), \
                    patch.object(circle.signal,"signal"),patch.object(circle.signal,"setitimer"):
                circle.run()
            self.assertEqual(events[0],("admit",b/circle.OUTPUTS[0]))
            self.assertEqual(events[-1],("native",b/'feather-p2-ui'/'derived',b/circle.OUTPUTS[1],
                                         dict(native_arm=True,exact273=True)))
            self.assertEqual(sum(x[0]=="native" for x in events),1)
            self.assertTrue(any(x[0]=='command' and 'submodule' in x[1] for x in events))
    def test_portable_failure_keeps_bounded_stage_not_false_native_evidence(self):
        with tempfile.TemporaryDirectory() as name:
            base=Path(name);(base/"start").write_text(str(circle.time.monotonic()))
            (base/"receipts").mkdir()
            real_run=subprocess.run
            def runner(args,**kwargs):
                if "unittest" in args:
                    return real_run([sys.executable,"-c","import sys;sys.exit(19)","not-for-the-receipt"],check=True)
            def git(args,**kwargs):return H if args[-1]=="HEAD" else circle.PARENT
            with patch.dict(os.environ,C,clear=True),patch.object(circle,"BASE",base), \
                    patch.object(circle.rt,"execute"),patch.object(circle.subprocess,"check_output",side_effect=git), \
                    patch.object(circle.subprocess,"run",side_effect=runner), \
                    patch.object(circle.runpy,"run_path",side_effect=AssertionError), \
                    patch.object(circle.signal,"signal"),patch.object(circle.signal,"setitimer"):
                with self.assertRaises(subprocess.CalledProcessError):circle.run()
            circle.collect(base)
            data=(base/"receipts"/circle.LANE).read_bytes()
            value=json.loads(data)
            self.assertLessEqual(len(data),2048)
            self.assertEqual((value["stage"],value["state"],value["exitCode"]),("LocalFilesHandoff-python","failed",19))
            self.assertFalse(value["nativeGateInvoked"]);self.assertNotIn(b"not-for-the-receipt",data)
            self.assertFalse((base/circle.OUTPUTS[1]).exists())

    def test_collect_rejects_oversize_lane(self):
        with tempfile.TemporaryDirectory() as name:
            base=Path(name);(base/"receipts").mkdir()
            (base/circle.LANE).write_text("x"*2049)
            with self.assertRaisesRegex(ValueError,"invalid-receipt-file"):circle.collect(base)
            self.assertEqual(list((base/"receipts").iterdir()),[])

    def test_collect_only_approved_json_and_reject_symlinks_oversize(self):
        for typ in ("valid","symlink","oversize","invalid"):
            with tempfile.TemporaryDirectory() as name:
                b=Path(name);q=b/"receipts";q.mkdir();out=b/circle.OUTPUTS[0]
                (b/"do-not-publish").write_text("unrelated")
                if typ=="symlink":out.symlink_to(b/"do-not-publish")
                else: out.write_text({"valid":"{}", "oversize":"x"*262145,"invalid":"[]"}[typ])
                if typ=="valid":
                    circle.collect(b);self.assertEqual([p.name for p in q.iterdir()],[out.name])
                else:
                    with self.assertRaises(ValueError):circle.collect(b)
                    self.assertEqual(list(q.iterdir()),[])
