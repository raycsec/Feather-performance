"""Bound an owned simulator build/tool invocation; never retry or mask timeout."""
import os
import signal
import subprocess
import sys

def main():
    seconds=int(sys.argv[1])
    if seconds<1 or seconds>2700:raise SystemExit('invalid time bound')
    p=subprocess.Popen(sys.argv[2:],start_new_session=True)
    try:return p.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        try:os.killpg(p.pid,signal.SIGTERM)
        except ProcessLookupError:pass
        try:p.wait(timeout=8)
        except subprocess.TimeoutExpired:
            try:os.killpg(p.pid,signal.SIGKILL)
            except ProcessLookupError:pass
            p.wait()
        print('simulator operation timed out',file=sys.stderr,flush=True)
        return 124

if __name__=='__main__':sys.exit(main())
