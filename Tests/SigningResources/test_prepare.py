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
