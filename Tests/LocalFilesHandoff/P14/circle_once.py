"""One manual Free-plan macOS job. Only native CircleCI values identify it.
The job's Free-plan one-hour maximum includes VM setup and artifact transfer;
we give the test process at most 50 minutes from the first local step.
"""
import json
import os
from pathlib import Path
import runpy
import signal
import subprocess
import sys
import time

import exact_evidence as ev
import runtime273 as rt

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
BASE = ev.CIRCLE_TEMP
PARENT = "f9758e9ecfe6a9d45eb20e42dd574160ff1f5657"
OUTPUTS = ("P14-runtime.json", "P13-local-picker.json")
SOFT_LIMIT = 50 * 60

class BudgetExpired(BaseException):
    pass

def collect(base):
    dest = base / "receipts"
    if base.is_symlink() or not dest.is_dir() or dest.is_symlink() or any(dest.iterdir()):
        raise ValueError("unexpected-receipt-directory")
    for name in OUTPUTS:
        source = base / name
        if source.is_symlink():
            raise ValueError("invalid-receipt-file")
        if not source.exists():
            continue
        if not source.is_file() or not 0 < source.stat().st_size <= 256 * 1024:
            raise ValueError("invalid-receipt-file")
        data = source.read_bytes()
        if len(data) > 256 * 1024 or not isinstance(json.loads(data),dict):
            raise ValueError("invalid-receipt-json")
        with (dest/name).open("xb") as f:
            f.write(data)

def run():
    if not ev.is_circle(os.environ):
        raise ValueError("manual-circle-only")
    ctx = ev.context(os.environ)
    if os.environ.get("P14_ALLOW_RUNTIME_INSTALL") != "0" or os.environ.get("P14_EXACT_RUNTIME") != "1":
        raise ValueError("preinstalled-exact-only")
    def git(*args):
        return subprocess.check_output(["git", *args],cwd=ROOT,text=True,timeout=30).strip()
    if git("rev-parse","HEAD") != ctx["source"] or git("rev-parse","HEAD^") != PARENT:
        raise ValueError("unexpected-checkout")
    if not BASE.is_dir() or BASE.is_symlink() or (BASE/"start").is_symlink():
        raise ValueError("unexpected-work-directory")
    start = float((BASE/"start").read_text())
    left = SOFT_LIMIT - (time.monotonic() - start)
    if not 0 < left <= SOFT_LIMIT:
        raise ValueError("no-time-left-for-native-gate")
    def expire(*_):
        raise BudgetExpired("P14 total execution budget expired")
    signal.signal(signal.SIGALRM,expire)
    signal.setitimer(signal.ITIMER_REAL,left)
    try:
        rt.execute(BASE/OUTPUTS[0])
        # Repeat the original host-independent preflight on this exact checkout.
        # Test code is not substituted for the later native product test.
        for sources,binary in ((("Feather/Utilities/ExternalDocuments/LibraryFileImport.swift","Tests/LocalFilesHandoff/model.swift"),"local-picker-model"),
                               (("Feather/Utilities/ExternalDocuments/LibrarySelectionOnce.swift","Tests/LocalFilesHandoff/PickerOnceCheck.swift"),"once-check")):
            subprocess.run(["swiftc","-swift-version","5",*sources,"-o",str(BASE/binary)],cwd=ROOT,check=True,timeout=90)
            subprocess.run([str(BASE/binary)],cwd=ROOT,check=True,timeout=60)
        for suite in ("Tests/LocalFilesHandoff","Tests/ExternalAppPicker"):
            subprocess.run([sys.executable,"-B","-m","unittest","discover","-s",suite,"-p","test*.py"],
                           cwd=ROOT,check=True,timeout=120)
        # Do not pull SDKs or sign anything. The public source revision pins
        # these same two submodules and their transitive pins in the GH lane.
        subprocess.run(["git","-c","credential.helper=","submodule","update","--init","--recursive","--depth","1"],
                       cwd=ROOT,check=True,timeout=240)
        gate = runpy.run_path(str(HERE.parent/"run.py"))
        gate["run"](BASE/"feather-p2-ui"/"derived",BASE/OUTPUTS[1],native_arm=True,exact273=True)
    finally:
        signal.setitimer(signal.ITIMER_REAL,0)

if __name__ == "__main__":
    if sys.argv[1:] == ["--collect"]:
        collect(BASE)
    elif sys.argv[1:]:
        raise SystemExit("unexpected arguments")
    else:
        run()
