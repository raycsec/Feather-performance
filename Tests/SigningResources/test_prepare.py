"""Apply the real build script to pristine local clones; never reset the working submodules."""
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as folder:
    temp = Path(folder)
    (temp / "Scripts").mkdir()
    shutil.copy2(root / "Scripts/prepare-performance.sh", temp / "Scripts")
    shutil.copytree(root / "Patches", temp / "Patches")
    for sub in ["Zsign", "IDeviceKitten"]:
        rev = subprocess.check_output(["git", "-C", root / sub, "rev-parse", "HEAD"], text=True).strip()
        subprocess.run(["git", "clone", "--quiet", "--no-checkout", root / sub, temp / sub], check=True)
        subprocess.run(["git", "-C", temp / sub, "checkout", "--quiet", "--detach", rev], check=True)
    def prepare(expected):
        r = subprocess.run(["bash", temp / "Scripts/prepare-performance.sh"], capture_output=True)
        assert r.returncode == expected, r.stderr
    prepare(0)
    final_bundle = (temp / "Zsign/src/bundle.cpp").read_bytes()
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-p12-certificate-safe.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-p12-complete-input.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-p12-provider-policy.patch"],check=True)
    prepare(0)  # upgrade exact P8 postimages and reject unrelated changes
    helper=temp/"Zsign/swift/utils.mm"; expectedHelper=helper.read_bytes()
    helper.write_bytes(expectedHelper+b"// not a known dependency revision\n")
    prepare(1)
    assert helper.read_bytes().endswith(b"// not a known dependency revision\n")
    helper.write_bytes(expectedHelper)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-p12-certificate-safe.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-p12-complete-input.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-p12-provider-policy.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-reviewed-log-privacy.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-reviewed-packaging.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-reviewed-diagnostics.patch"],check=True)
    subprocess.run(["git","-C",temp/"Zsign","apply","--reverse",temp/"Patches/Zsign-reviewed-identity.patch"],check=True)
    bundle = temp / "Zsign/src/bundle.cpp"
    # Known v1 from the first adapter: only these metadata checks were absent.
    generated = bundle.read_bytes()
    v1 = generated.replace(b'if (!jvInfo.read_plist_from_file("%s/Info.plist", strFolder.c_str())) return false;',
                           b'jvInfo.read_plist_from_file("%s/Info.plist", strFolder.c_str());', 1)
    begin = v1.index(b"bool ZBundle::GenerateCodeResources(")
    v1 = v1[:begin] + v1[begin:].replace(b'\n\tif (strBundleExe.empty()) return false;', b'', 1)
    bundle.write_bytes(v1)
    prepare(0)
    assert bundle.read_bytes() == final_bundle
    private_log = temp / "Zsign/src/common/log.cpp"
    before_log = private_log.read_bytes()
    extra_log = before_log + b"// Independent local logging change.\n"
    private_log.write_bytes(extra_log)
    prepare(1)
    assert private_log.read_bytes() == extra_log
    private_log.write_bytes(before_log)
    target = temp / "Zsign/src/common/sha.cpp"
    after = target.read_bytes()
    prepare(0)
    assert target.read_bytes() == after
    changed = after + b"// independently edited\n"
    target.write_bytes(changed)
    prepare(1)
    assert target.read_bytes() == changed
    target.write_bytes(after)
    subprocess.run(["git", "-C", temp / "Zsign", "add", "src/common/sha.cpp"], check=True)
    prepare(1)  # staged dependency edits cannot be silently accepted
    print("PASS: pinned pristine prepare, postimage/idempotence, staged and unstaged edit refusal")
