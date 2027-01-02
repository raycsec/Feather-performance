"""Optional exact-runtime admission. Never silently select an older installed runtime."""
import argparse, importlib.util, json, os, platform, signal, subprocess, tempfile
from pathlib import Path
spec=importlib.util.spec_from_file_location("p14_exact_evidence",Path(__file__).with_name("exact_evidence.py"))
ev=importlib.util.module_from_spec(spec);spec.loader.exec_module(ev)
RUNTIME = ev.RUNTIME
BUILD = "24C64"
DEVICE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
GIB = 2**30
# A policy floor for the downloaded image, installed runtime, device, Xcode and app;
# not a claim that every public runner offers this space.
INSTALL_MIN = 48*GIB
EXISTING_MIN = 12*GIB

class AdmissionError(Exception): pass

def command(args, timeout, stage):
    with tempfile.TemporaryFile() as log:
        p=subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try: rc=p.wait(timeout)
        except subprocess.TimeoutExpired:
            try: os.killpg(p.pid,signal.SIGKILL)
            except ProcessLookupError: pass
            p.wait(); raise AdmissionError(stage+"-timeout")
        if rc: raise AdmissionError(stage+"-failed")
        if log.tell()>8*2**20: return ""  # do not retain long raw build logs
        log.seek(0); return log.read().decode(errors="replace").strip()

def inspect(rows):
    try: return ev.exact_registration(rows) is not None
    except ev.EvidenceError as e: raise AdmissionError(str(e)) from None

def choose_download(present,free,allowed):
    if present:
        if free<EXISTING_MIN: raise AdmissionError("insufficient-space-to-test")
        return False
    if not allowed: raise AdmissionError("exact-runtime-not-installed")
    if free<INSTALL_MIN: raise AdmissionError("insufficient-space-to-install-and-test")
    return True

def prepare_runtime(report,tmp,read,run,space,allowed,save):
    observed=read()
    before=space()
    report.update(preinstalled=observed is not None,freeBytesBefore=before,downloadAttempts=0,importAttempts=0)
    save()
    if choose_download(observed is not None,ev.minimum(before),allowed):
        with tempfile.TemporaryDirectory(prefix="p14-runtime-",dir=tmp) as staging:
            report.update(stage="official-download",downloadAttempts=1);save()
            run(["xcodebuild","-downloadPlatform","iOS","-buildVersion","27.3","-architectureVariant","arm64","-exportPath",staging],900,"official-download")
            # On the standard ARM host Apple's download can register the final
            # runtime itself. Do not require a DMG or attempt to register it twice.
            observed=read()
            if observed is None:
                choose_download(True,ev.minimum(space()),False)
                d=Path(staging).resolve();images=list(d.rglob("*.dmg"))
                if len(images)!=1 or not images[0].is_file() or images[0].is_symlink() or images[0].resolve()!=images[0] or not 0<images[0].stat().st_size<12*GIB:
                    raise AdmissionError("unexpected-runtime-artifact")
                report.update(stage="official-import",importAttempts=1);save()
                run(["xcodebuild","-importPlatform",str(images[0])],600,"official-import")
                observed=read()
                if observed is None: raise AdmissionError("runtime-still-absent")
    after=space();choose_download(True,ev.minimum(after),False)
    report.update(result="installed-and-verified",stage="registered-before-boot",observedRuntime=observed,freeBytesAfter=after);save()

def execute(out):
    base=ev.work_temp(os.environ);devdir=Path(os.environ["DEVELOPER_DIR"])
    circle=ev.is_circle(os.environ)
    if circle:
        ev.context(os.environ)
        if os.environ.get("P14_ALLOW_RUNTIME_INSTALL") != "0" or out != base/"P14-runtime.json":
            raise AdmissionError("circle-preinstalled-only")
        eligible=str(devdir)==ev.CIRCLE_DEV
    else:
        eligible=(os.environ.get("GITHUB_REPOSITORY")=="raycsec/Feather-performance" and os.environ.get("RUNNER_ARCH")=="ARM64"
                  and str(devdir)=="/Applications/Xcode_27.3.app/Contents/Developer")
    if not eligible or platform.system()!="Darwin" or platform.machine()!="arm64":
        raise AdmissionError("wrong-host")
    if out.exists() or out.is_symlink(): raise AdmissionError("stale-runtime-receipt")
    report=dict(ev.context(os.environ),requiredRuntime="27.3",requiredBuild=BUILD,result="unverified")
    def save(): out.write_text(json.dumps(report,sort_keys=True))
    save()
    try:
        xcode=command(["xcodebuild","-version"],30,"xcode-version")
        sdk=command(["xcrun","--sdk","iphonesimulator","--show-sdk-version"],30,"sdk-version")
        if xcode!="Xcode 27.3\nBuild version 27C47" or sdk!="27.3": raise AdmissionError("wrong-apple-toolchain")
        report.update(xcode=xcode,simulatorSDK=sdk,architecture=platform.machine());save()
        def read():
            return ev.exact_registration(json.loads(command(["xcrun","simctl","list","runtimes","--json"],90,"before-boot-runtime-registration"))["runtimes"])
        prepare_runtime(report,base,read,command,ev.volume_free,not circle and os.environ.get("P14_ALLOW_RUNTIME_INSTALL")=="1",save)
    except (OSError,ValueError,KeyError,AdmissionError) as e:
        report.update(result="not-admitted",stage=str(e) if isinstance(e,(AdmissionError,ev.EvidenceError)) else type(e).__name__);save();raise
if __name__=="__main__":
    a=argparse.ArgumentParser();a.add_argument("output",type=Path);execute(a.parse_args().output)
