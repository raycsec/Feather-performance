"""Apple Silicon lane: exact toolchain, same owned device, no fallback or CI rerun."""
import json
import os
import stat
import re
import errno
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


def _bounded(path,limit):
    try:
        fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
        try:
            sb=os.fstat(fd)
            if not stat.S_ISREG(sb.st_mode) or sb.st_nlink!=1:return 'not-regular',b''
            if sb.st_size>limit:return 'wrong-size',b''
            data=os.read(fd,limit+1)
            return ('read',data) if len(data)<=limit else ('wrong-size',b'')
        finally:os.close(fd)
    except FileNotFoundError:return 'absent',b''
    except OSError as e:return ('symlink' if e.errno==errno.ELOOP else 'unreadable'),b''

def _marker(path,nonce):
    state,data=_bounded(path,36)
    if state!='read':return state
    if len(data)!=36:return 'wrong-size'
    return 'matched' if data==nonce.encode('ascii') else 'different-nonce'

def _host_pid(pid):
    # POSIX signal 0 never sends a signal. PID reuse is possible; diagnostic only.
    try:os.kill(pid,0);return 'pid-present'
    except ProcessLookupError:return 'pid-absent'
    except PermissionError:return 'pid-inaccessible'
    except (OSError,OverflowError):return 'pid-unknown'

def _phase(path,pid,nonce):
    if path is None:return {'status':'not-requested'}
    state,data=_bounded(path,160)
    if state!='read':return {'status':state}
    fields=data.split(b'|')
    if len(fields)!=5:return {'status':'invalid'}
    origin,tag,name,domain,err=fields
    if origin!=str(pid).encode():return {'status':'other-launch'}
    allowed={b'main-entered',b'app-launched',b'wrong-scene',b'scene-connected',b'invalid-arguments',
             b'source-publication-failed',b'missing-window',b'scene-active',b'cache-directory-failed',b'marker-write-failed',b'marker-written'}
    if name not in allowed or domain not in (b'none',b'posix',b'cocoa',b'other') or not re.fullmatch(rb'-?[0-9]{1,9}',err):
        return {'status':'invalid'}
    if tag!=nonce.encode('ascii'):
        return {'status':'missing-nonce-on-returned-pid' if tag==b'-' else 'other-launch'}
    return {'status':'current','phase':name.decode(),'errorDomain':domain.decode(),'errorCode':int(err)}

def write_launch_marker(tool,dev,bid,marker,old,nonce,until,sleep,now,diagnostic=None,emit=None):
    # As before, ONLY the new 36-byte nonce, not a PID/phase/timeout, succeeds.
    if old is None:
        if _bounded(marker,36)[0]!='absent':raise EnvironmentMismatch('unexpected-preexisting-shelf-marker')
    elif old==nonce or _marker(marker,old)!='matched':
        raise EnvironmentMismatch('shelf-marker-changed-between-boots')
    fact={'state':'launch-requested','returnedPID':False}
    def save():
        if emit:emit(dict(fact))
    save()
    try:
        val=tool('xcrun','simctl','launch',dev,bid,'--p13-ready',nonce,limit=60,stage='launch-shelf')
    except Exception:
        fact['state']='launch-command-error';save();raise
    m=re.fullmatch(re.escape(bid)+r': ([1-9][0-9]{0,9})',val)
    if not m or int(m.group(1))>2147483647:
        fact['state']='unexpected-launch-output';save();raise EnvironmentMismatch('shelf-launch-no-pid')
    pid=int(m.group(1));fact.update(state='waiting-for-marker',returnedPID=True);save()
    start=now();end=start+until
    while True:
        state=_marker(marker,nonce)
        if state=='matched' or now()>=end:
            fact.update(state='verified' if state=='matched' else 'deadline-after-launch',
                        marker=state,waitSeconds=round(now()-start,2),hostPIDSample=_host_pid(pid),
                        fixturePhase=_phase(diagnostic,pid,nonce))
            save()
            if state=='matched':return nonce
            raise EnvironmentMismatch('shelf-not-ready-after-launch')
        sleep(.25)
