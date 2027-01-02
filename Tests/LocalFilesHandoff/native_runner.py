"""Apple Silicon lane: exact toolchain, same owned device, no fallback or CI rerun."""
import json
import os
import signal
import subprocess
import time

RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-26-2'
DEVICE = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'


class EnvironmentMismatch(ValueError):
    pass


def validate(arch, xcode, sdk, runtimes, devices):
    if arch != 'Darwin arm64' or xcode.splitlines() != ['Xcode 26.3', 'Build version 17C529'] or sdk != '26.2':
        raise EnvironmentMismatch('wrong-native-host-toolchain')
    rt = [r for r in runtimes if r.get('identifier') == RUNTIME and r.get('isAvailable') is True]
    if len(rt) != 1 or rt[0].get('version') != '26.2':
        raise EnvironmentMismatch('required-runtime-unavailable')
    if sum(d.get('identifier') == DEVICE for d in devices) != 1:
        raise EnvironmentMismatch('required-device-type-unavailable')
    return {'runner':'macos-26','architecture':'arm64','xcode':'26.3','build':'17C529',
            'sdk':sdk,'runtime':rt[0]['version'],'deviceType':'iPhone 17'}


def verify_environment(tool):
    return validate(tool('uname','-sm'),tool('xcodebuild','-version'),
                    tool('xcrun','--sdk','iphonesimulator','--show-sdk-version'),
                    json.loads(tool('xcrun','simctl','list','runtimes','--json',limit=30,stage='list-runtimes'))['runtimes'],
                    json.loads(tool('xcrun','simctl','list','devicetypes','--json',limit=30,stage='list-device-types'))['devicetypes'])


def compile_release(root, derived, budget=3600, sample=None, interval=5):
    # On timeout stop only the build process group created for this invocation.
    start = time.monotonic()
    if sample: sample()
    p = subprocess.Popen(['bash',str(root/'Tests/LocalFilesHandoff/build_arm.sh'),str(derived)],
                         cwd=root,start_new_session=True)
    try:
        if not sample:
            rc=p.wait(timeout=budget)
        else:
            end=start+budget
            while True:
                remaining=end-time.monotonic()
                if remaining<=0: raise subprocess.TimeoutExpired(p.args,budget)
                try:
                    rc=p.wait(timeout=min(interval,remaining))
                    sample()
                    break
                except subprocess.TimeoutExpired:
                    sample()
    except subprocess.TimeoutExpired:
        raise EnvironmentMismatch('release-build-timeout') from None
    finally:
        if p.poll() is None:
            try: os.killpg(p.pid,signal.SIGKILL)
            except ProcessLookupError: pass
            p.wait()
    if rc:
        raise EnvironmentMismatch('release-build-failed')
    return round(time.monotonic()-start, 2)


def with_parked_device(shutdown, build, boot, attest, prove):
    # Park the one already-proved fixture VM while compiling on a 7 GiB machine.
    # Resume that SAME device only, verify the installed identity again and
    # require a second launch's fresh nonce. No reinstall or new device here.
    shutdown()
    seconds = build()
    boot()
    attest()
    prove()
    return seconds


def write_launch_marker(tool, dev, bid, marker, old, nonce, until, sleep, now):
    # The first boot must be fresh. On the second, prove this is the SAME data
    # container rather than accepting an unrelated install or a cached launch.
    def matches(expected):
        return (marker.is_file() and not marker.is_symlink() and marker.stat().st_size==36
                and marker.read_bytes()==expected.encode('ascii'))
    if old is None:
        if marker.exists() or marker.is_symlink():
            raise EnvironmentMismatch('unexpected-preexisting-shelf-marker')
    elif old == nonce or not matches(old):
        raise EnvironmentMismatch('shelf-marker-changed-between-boots')
    import re
    launched=tool('xcrun','simctl','launch',dev,bid,'--p13-ready',nonce,limit=60,stage='launch-shelf')
    if re.fullmatch(re.escape(bid)+r': [1-9][0-9]*',launched) is None:
        raise EnvironmentMismatch('shelf-launch-no-pid')
    end=now()+until
    while not matches(nonce):
        if now()>=end: raise EnvironmentMismatch('shelf-not-ready-after-launch')
        sleep(.25)
    return nonce
