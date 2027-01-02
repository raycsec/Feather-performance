"""Fail-closed, bundle-scoped admission. One RPC; real launch still required."""
import os
from pathlib import Path
import re
import uuid

PREFIX='org.example.feather.picker-shelf.r'


def new_identity():
    return PREFIX + uuid.uuid4().hex


def valid_identity(value):
    return bool(re.fullmatch(re.escape(PREFIX)+r'[0-9a-f]{32}',value))


def owned_booted(devices, runtime, dev, name):
    rows=[(rt,d) for rt,ds in devices.items() for d in ds
          if str(d.get('udid','')).lower()==dev.lower()]
    return (len(rows)==1 and rows[0][0]==runtime and rows[0][1].get('name')==name
            and rows[0][1].get('isAvailable') is True and rows[0][1].get('state')=='Booted')


def owned_simctl(path, developer):
    # Resolve once. Distinguish SDK tool discovery from calls into CoreSimulator.
    expect=(Path(developer)/'usr/bin/simctl').resolve(strict=True)
    actual=Path(path).resolve(strict=True)
    return actual if actual==expect and actual.is_file() and os.access(actual,os.X_OK) else None


def admit_once(host, facts, command_error, fail):
    if not valid_identity(host.bid):
        raise fail('expected-run-specific-fixture')
    if facts.get('installAttempts') != 0:
        raise fail('install-already-attempted')
    facts['installAttempts']=1
    result='returned'
    try: host.sim('install-owned-unique-shelf','install',host.expected,limit=180)
    except command_error as e:
        if e.kind!='timeout':raise
        result='client-timeout'
    facts['installRPC']=result
    # A timeout might occur after commit. Do not list all installed apps,
    # guess absence, re-install, or restart the daemon. Verify the real,
    # freshly generated target via the container returned by CoreSimulator.
    attest_target(host,command_error)
    facts['outcome']='specific-bundle-matched-after-'+result


def attest_target(host, command_error):
    # An explicit mismatch/nonzero response is never accepted as 'not yet ready'.
    # One extra read-only lookup is allowed ONLY after a client timeout.
    for i in range(2):
        try:
            host.attest_bundle()
            return
        except command_error as e:
            if e.kind!='timeout' or i:raise
