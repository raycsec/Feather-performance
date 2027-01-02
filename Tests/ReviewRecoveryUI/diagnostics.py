"""Allowlisted observations only. None of these fields can satisfy a success gate."""
import json
import os
import re
import signal
import subprocess
import tempfile
import time

METHOD = "testUnresolvedRecheckAndReselectionRequireFreshConsent"
REPAIR = "testMissingCredentialRepairRequiresValidatedInputAndExplicitNewConsent"
METHODS = (METHOD, REPAIR)
CASES = {"reselection": METHOD, "credential": REPAIR}
STAGES = frozenset("""
repair-enter repair-launched repair-begin-visible repair-blocked secure-form reject-wrong
repaired-fresh-review repair-complete reselect-enter reselect-launched reselect-begin-visible
initial-blocked still-blocked choose-B changed-material-still-blocked fresh-file-review reselect-complete
""".split())
HOST_STAGES = frozenset("""
host-visible begin-accepted report-read sheet-visible repair-form-visible repair-rejected
credential-added identity-selected worker-ended consent-receipt-written fixture-error
""".split())
MARK = re.compile(rb"\bP8_REVIEW_UI ([a-z][a-z-]*)(?=\s|$)")
XCT = re.compile(rb"""Test Case\s+'(?:-\[[^\]\s]+\s+|[^']+[./])(test\w+)(?:\(\))?\]?'\s+(started|passed|failed)\b""")

def extract_witness(stream):
    stages, events = [], []
    stream.seek(0)
    # Raw logs, test text input, names, machine paths and XCResult attachments
    # are not returned. Keep a bounded tail of enumerated, synthetic markers.
    while True:
        line = stream.readline(65536)
        if not line:
            break
        for raw in MARK.findall(line):
            tag = raw.decode("ascii")
            if tag in STAGES and (not stages or stages[-1] != tag):
                stages = (stages + [tag])[-32:]
        for raw, state in XCT.findall(line):
            method = raw.decode("ascii")
            if method in METHODS:
                events = (events + [{"method": method, "event": state.decode("ascii")}])[-12:]
    return stages, events

def run_xctest(argv, timeout, *, grace=5):
    """Observe only this owned subprocess group; allow the bundler to finalize."""
    start = time.monotonic()
    with tempfile.TemporaryFile() as output:
        proc = subprocess.Popen(list(map(str, argv)), stdin=subprocess.DEVNULL,
                                stdout=output, stderr=subprocess.STDOUT, start_new_session=True)
        expired = False
        try:
            try:
                proc.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                expired = True
                try:
                    os.killpg(proc.pid, signal.SIGINT)
                except ProcessLookupError:
                    pass
                try:
                    proc.wait(timeout=grace)
                except subprocess.TimeoutExpired:
                    pass
        finally:
            if proc.poll() is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                proc.wait(timeout=10)
        stages, events = extract_witness(output)
        return {
            "exit": proc.returncode, "timeout": expired, "budgetSeconds": timeout,
            "elapsedSeconds": round(time.monotonic() - start, 2),
            "testStages": stages, "xctestEvents": events,
        }

def bounded_dict(file):
    if file.is_symlink() or not file.is_file() or file.stat().st_size > 2048:
        return {}
    with file.open("rb") as f:
        raw = f.read(2049)
    if len(raw) > 2048:
        return {}
    try:
        record = json.loads(raw)
        return record if isinstance(record, dict) else {}
    except (UnicodeError, ValueError):
        return {}

def host_progress(file):
    value = bounded_dict(file)
    if set(value) != {"phase", "generation", "case"}:
        return None
    if not isinstance(value["phase"], str) or value["phase"] not in HOST_STAGES:
        return None
    if not isinstance(value["case"], str) or value["case"] not in CASES:
        return None
    if type(value["generation"]) is not int or not 0 <= value["generation"] <= 4:
        return None
    return value
