import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
import diagnostics as diag
import run

class ReviewDiagnosticTests(unittest.TestCase):
    def test_timeout_retains_redacted_partial_xctest_observation(self):
        # Run a real child; deliberately mixed input must never escape the narrow receipt.
        message = "Test Case '-[ReviewHarnessUI.RecoveryUI "+diag.REPAIR+"]' started.\nP8_REVIEW_UI repair-enter\nP8_REVIEW_UI private-not-allowlisted\nSENSITIVE_SENTINEL: /tmp/foo.key\n"
        code="import time; print("+repr(message)+",flush=True); time.sleep(10)"
        receipt=diag.run_xctest([sys.executable,"-c",code],0.5,grace=0.5)
        self.assertTrue(receipt["timeout"])
        self.assertEqual(receipt["testStages"],["repair-enter"])
        self.assertEqual(receipt["xctestEvents"],[{"method":diag.REPAIR,"event":"started"}])
        self.assertNotIn("SENSITIVE_SENTINEL",json.dumps(receipt))
        self.assertNotIn("/tmp/foo.key",json.dumps(receipt))
        self.assertNotIn("private-not-allowlisted",json.dumps(receipt))
        self.assertLess(receipt["elapsedSeconds"],8)

    def test_replayed_prefix_inside_traceback_is_not_a_second_record(self):
        start = f"Test Case '-[ReviewHarnessUI.RecoveryUI {diag.REPAIR}]' started."
        prefix = start + "\nP8_REVIEW_UI repair-enter\n"
        # SIGINT tracebacks on newer Python quote the source line passed to -c.
        # A diagnostic logger or code excerpt can similarly repeat a prefix.
        replay = "    import time; print(" + repr(prefix) + ",flush=True); time.sleep(10)"
        output = "\n".join((prefix, replay, "echo: " + start, start + " not a record",
                            "note: P8_REVIEW_UI secure-form", "x"*65536+start))
        stages, events = diag.extract_witness(io.BytesIO(output.encode()))
        self.assertEqual(stages, ["repair-enter"])
        self.assertEqual(events, [{"method": diag.REPAIR, "event": "started"}])

    def test_independent_matching_records_do_not_collapse(self):
        a = f"Test Case '-[ReviewHarnessUI.RecoveryUI {diag.REPAIR}]' started."
        b = f"Test Case 'ReviewHarnessUI.RecoveryUI.{diag.REPAIR}()' passed (4.1 seconds)."
        out = "\r\n".join((a,a,b,"P8_REVIEW_UI choose-B")).encode()
        stages, events = diag.extract_witness(io.BytesIO(out))
        self.assertEqual(stages, ["choose-B"])
        self.assertEqual(events, [{"method": diag.REPAIR, "event": state}
                                  for state in ("started","started","passed")])

    def test_process_exit_and_no_marker_are_not_test_verdicts(self):
        for status in (0,1):
            with self.subTest(status=status):
                d=diag.run_xctest([sys.executable,"-c",f"raise SystemExit({status})"],3)
                self.assertFalse(d["timeout"])
                self.assertEqual(d["exit"],status)
                self.assertEqual(d["testStages"],[])
                self.assertEqual(d["xctestEvents"],[])

    def test_only_allowlisted_bounded_host_snapshot(self):
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/"stage"
            ok={"phase":"sheet-visible","case":"credential","generation":1}
            path.write_text(json.dumps(ok));self.assertEqual(diag.host_progress(path),ok)
            for extra in ({"generation":True},{"generation":5},{"case":"someone"},{"phase":"typed password"},{"x":34}):
                path.write_text(json.dumps({**ok,**extra}));self.assertIsNone(diag.host_progress(path))
            path.write_bytes(b'x'*2049);self.assertIsNone(diag.host_progress(path))
            path.write_text('invalid');self.assertIsNone(diag.host_progress(path))
            other=Path(td)/"link";other.symlink_to(path)
            self.assertIsNone(diag.host_progress(other))

    def test_one_case_never_proves_two_and_requires_exact_counter(self):
        summary={"passedTests":1,"failedTests":0,"skippedTests":0}
        tree={"testNodes":[{"nodeType":"Test Case","nodeIdentifier":"RecoveryUI/"+diag.REPAIR+"()","result":"Passed"}]}
        run.verify_cases(summary,tree,{diag.REPAIR:run.REPAIR_COUNTS},(diag.REPAIR,))
        for receipt,required in [
            ({diag.REPAIR:{**run.REPAIR_COUNTS,"rejectedWrongCredential":0}},(diag.REPAIR,)),
            ({diag.REPAIR:run.REPAIR_COUNTS},diag.METHODS),
            ({diag.REPAIR:run.REPAIR_COUNTS,diag.METHOD:run.COUNTS},(diag.REPAIR,)),
            ({diag.METHOD:run.COUNTS},(diag.METHOD,)),
        ]:
            with self.assertRaises(run.Failure):run.verify_cases(summary,tree,receipt,required)
        with self.assertRaises(run.Failure):run.verify_receipts(summary,tree,run.COUNTS,run.REPAIR_COUNTS)

    def test_no_false_start_or_unbounded_duplicate_events(self):
        lines=("P8_REVIEW_UI secure-form\nP8_REVIEW_UI notallowed\n"*200).encode()
        stage,events=diag.extract_witness(io.BytesIO(lines))
        self.assertEqual(stage,["secure-form"]);self.assertFalse(events)
