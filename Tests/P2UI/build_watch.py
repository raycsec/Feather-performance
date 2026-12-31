"""Passive progress from this invocation's DerivedData only. Never infer a pass or retry."""
import os
from pathlib import Path
import subprocess
import sys
import time


def counts(derived):
    # Names are never logged; timestamps/counts are diagnostic, NOT percentages.
    # Bound even a pathological build tree. Partial counts are labelled as such.
    deadline = time.monotonic() + 2
    objects = modules = scanned = 0
    partial = []
    def unreadable(_):
        if not partial: partial.append(True)
    for _, dirs, files in os.walk(derived/'Build', onerror=unreadable, followlinks=False):
        scanned += len(dirs) + len(files)
        if time.monotonic() >= deadline or scanned > 100000:
            return f'objects={objects} swiftmodules={modules} partial=1'
        objects += sum(n.endswith('.o') for n in files)
        modules += sum(n.endswith('.swiftmodule') for n in files)
    return f'objects={objects} swiftmodules={modules} partial={int(bool(partial))}'


def watch(derived, cmd, interval=90):
    start = time.monotonic()
    print('P6_UI build.start', flush=True)
    # Inherit stderr and stdout; compiler diagnostics are not grep-filtered. No
    # alternate build, detached process group, retry or progress-based timeout.
    process = subprocess.Popen(cmd)
    while True:
        try:
            rc = process.wait(timeout=interval)
            break
        except subprocess.TimeoutExpired:
            print(f'P6_UI build.running wall_seconds={int(time.monotonic()-start)} {counts(derived)}', flush=True)
    print(f'P6_UI build.exit rc={rc} wall_seconds={int(time.monotonic()-start)}', flush=True)
    return rc if rc >= 0 else 128-rc


if __name__ == '__main__':
    raise SystemExit(watch(Path(sys.argv[1]), sys.argv[2:]))
