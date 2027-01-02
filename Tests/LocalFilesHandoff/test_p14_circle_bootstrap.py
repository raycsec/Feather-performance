"""Exercise the shipped Circle shell fragment with a test-only temp path/Git stub."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from test_p14_circle import C, H, ev

CONF=(Path(__file__).resolve().parents[2]/".circleci/config.yml").read_text()
PARENT="9111ae04faee3d7216332012b1d19378f80a2706"
def command():
    part=CONF.split("command: |\n",1)[1].split("\n      - run:",1)[0]
    return "\n".join(line[12:] for line in part.splitlines())
def invoke(changes=None, fetch_fails=False, wrong_parent=False):
    with tempfile.TemporaryDirectory() as raw:
        d=Path(raw);base=d/"result";stub=d/"git"
        stub.write_text('#!/bin/bash\n'
                        'printf "%s\\n" "$1" >> "$GIT_STUB_CALLS"\n'
                        'case "$1" in\n'
                        'init|checkout) exit 0;;\n'
                        '-c) exit "$GIT_STUB_FETCH";;\n'
                        'rev-parse) if test "$2" = "FETCH_HEAD"; then echo "$CIRCLE_SHA1"; else echo "$GIT_STUB_PARENT"; fi;;\n'
                        '*) exit 9;; esac\n')
        stub.chmod(0o700)
        e=dict(C,PATH=raw+":"+os.environ["PATH"],GIT_STUB_CALLS=str(d/"calls"),
               GIT_STUB_FETCH="6" if fetch_fails else "0",GIT_STUB_PARENT="0"*40 if wrong_parent else PARENT)
        e.update(changes or {})
        script=command().replace("base=/tmp/feather-p14-circle","base="+str(base))
        r=subprocess.run(["bash","-c",script],cwd=d,env=e,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
        note=(base/"P14-identity.txt").read_text()
        calls=(d/"calls").read_text() if (d/"calls").exists() else ""
        return r.returncode,note,calls
class ActualCircleShell(unittest.TestCase):
    def test_org_and_project_display_names_are_not_vcs_identifiers(self):
        status,note,calls=invoke({"CIRCLE_PROJECT_USERNAME":"Max CI","CIRCLE_PROJECT_REPONAME":"custom dashboard label"})
        self.assertEqual(status,0);self.assertIn("checkout verified".replace(" ",": "),note)
        self.assertIn("public",CONF);self.assertIn("-c",calls)
        self.assertLess(len(note),1024);self.assertNotIn("Max CI",note)
    def test_checks_run_before_git_report_all_bad_fields_without_their_values(self):
        status,note,calls=invoke({"P14_REPO_OWNER":"private-test-value","CIRCLE_PROJECT_ID":"wrong","CIRCLE_SHA1":""})
        self.assertNotEqual(status,0);self.assertEqual(calls,"")
        for key in ("circle-project-id","vcs-repository-owner","sha-format"):
            self.assertIn(key+": mismatch",note)
        self.assertNotIn("private-test-value",note)
        self.assertIn("identity: rejected",note)
    def test_job_one_and_manual_rerun_are_not_admitted(self):
        for value in ("1","2","3","4","5","6","7","8","10",""):
            status,note,calls=invoke({"CIRCLE_BUILD_NUM":value,"P14_APPROVED_BUILD":value})
            self.assertNotEqual(status,0);self.assertIn("job-number: mismatch",note);self.assertEqual(calls,"")
    def test_missing_workflow_no_false_acceptance(self):
        status,note,calls=invoke({"CIRCLE_WORKFLOW_JOB_ID":""})
        self.assertNotEqual(status,0);self.assertIn("workflow-job-id: missing-or-malformed",note);self.assertEqual(calls,"")
    def test_checkout_failure_records_stage_before_product_code(self):
        for options,expected in [({"fetch_fails":True},"public-fetch"),({"wrong_parent":True},"checkout-parent")]:
            status,note,calls=invoke(**options)
            self.assertNotEqual(status,0);self.assertIn(expected+": failed",note)
            self.assertNotIn("checkout: verified",note)
