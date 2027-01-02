"""Optional exact-runtime admission. Never silently select an older installed runtime."""
import argparse, json, os, platform, shutil, signal, subprocess, tempfile
from pathlib import Path
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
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
    hit=[r for r in rows if r.get("identifier")==RUNTIME]
    if not hit: return False
    if len(hit)!=1 or hit[0].get("isAvailable") is not True or hit[0].get("version")!="27.3" or hit[0].get("buildversion")!=BUILD:
        raise AdmissionError("runtime-identifier-present-but-not-exact")
    return True

def choose_download(present,free,allowed):
    if present:
        if free<EXISTING_MIN: raise AdmissionError("insufficient-space-to-test")
        return False
    if not allowed: raise AdmissionError("exact-runtime-not-installed")
    if free<INSTALL_MIN: raise AdmissionError("insufficient-space-to-install-and-test")
    return True

def execute(out):
    base=Path(os.environ["RUNNER_TEMP"]); devdir=Path(os.environ["DEVELOPER_DIR"])
    if (os.environ.get("GITHUB_REPOSITORY")!="raycsec/Feather-performance" or os.environ.get("RUNNER_ARCH")!="ARM64"
            or str(devdir)!="/Applications/Xcode_27.3.app/Contents/Developer" or platform.system()!="Darwin" or platform.machine()!="arm64"):
        raise AdmissionError("wrong-host")
    if command(["xcodebuild","-version"],30,"xcode-version")!="Xcode 27.3\nBuild version 27C47" or command(["xcrun","--sdk","iphonesimulator","--show-sdk-version"],30,"sdk-version")!="27.3":
        raise AdmissionError("wrong-apple-toolchain")
    def installed():
        return inspect(json.loads(command(["xcrun","simctl","list","runtimes","--json"],90,"runtime-query"))["runtimes"])
    report=dict(requiredRuntime="27.3",requiredBuild=BUILD,result="unverified")
    def save(): out.write_text(json.dumps(report,sort_keys=True))
    save()
    try:
        present=installed()
        free=min(shutil.disk_usage(base).free,shutil.disk_usage("/Library/Developer").free)
        report.update(preinstalled=present,availableGiB=free//GIB);save()
        if choose_download(present, free, os.environ.get("P14_ALLOW_RUNTIME_INSTALL")=="1"):
            with tempfile.TemporaryDirectory(prefix="p14-runtime-",dir=base) as d:
                command(["xcodebuild","-downloadPlatform","iOS","-buildVersion","27.3","-architectureVariant","arm64","-exportPath",d],900,"official-download")
                images=list(Path(d).rglob("*.dmg"))
                if len(images)!=1 or images[0].is_symlink() or not images[0].is_file(): raise AdmissionError("unexpected-runtime-artifact")
                command(["xcodebuild","-importPlatform",str(images[0])],600,"official-import")
            if not installed(): raise AdmissionError("runtime-still-absent")
        free=min(shutil.disk_usage(base).free,shutil.disk_usage("/Library/Developer").free)
        choose_download(True,free,False)
        report.update(result="installed-and-verified",freeAfterGiB=free//GIB);save()
    except (OSError,ValueError,KeyError,AdmissionError) as e:
        report.update(result="not-admitted",stage=str(e) if isinstance(e,AdmissionError) else type(e).__name__);save();raise
if __name__=="__main__":
    a=argparse.ArgumentParser();a.add_argument("output",type=Path);execute(a.parse_args().output)
