"""Offline checks for the two canonical repository entry points; no GitHub session or network required."""
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[2]
PAGES = ("README.md", "README.zh-CN.md")
SHARED_TARGETS = {
    "https://github.com/raycsec/Feather-performance/actions/workflows/feather-performance.yml?query=branch%3Awork%2Fperformance-background",
    "Docs/build-evidence/", ".github/workflows/feather-performance.yml",
    "Docs/REQUIREMENTS-P6.zh-CN.md", "Docs/REQUIREMENTS-P7.zh-CN.md",
    "Tests/Performance4/README.zh-CN.md", "Tests/Performance4/Isolation/README.zh-CN.md",
    "LICENSE", "ThirdPartyNotices/", "AltSourceKit/LICENSE", "NimbleKit/LICENSE",
}
WORKFLOW = ".github/workflows/feather-performance.yml"

def require(ok, message):
    if not ok:
        raise ValueError(message)

def check(root=ROOT):
    require(not (root / ".github/README.md").exists(), "GitHub would display a different front page")
    workflow = (root / WORKFLOW).read_text()
    require("name: Feather-unsigned\n" in workflow and "p2_release_picker:" in workflow and
            "Tests/P3UI/run.sh test" in workflow, "workflow target or independent test entry point moved")
    for name, other in zip(PAGES, reversed(PAGES)):
        content = (root / name).read_text()
        # The public entry points use simple inline Markdown links (no reference definitions or raw HTML).
        links = set(re.findall(r'\]\(([^\s)]+)\)', content))
        require(SHARED_TARGETS <= links and other in links, f"{name}: missing reciprocal, source or evidence link")
        for link in links:
            dst = urlsplit(link)
            require(not dst.scheme or dst.scheme == "https", f"{name}: unexpected URI scheme")
            if not dst.scheme:
                path = (root / unquote(dst.path)).resolve()
                require(path.is_relative_to(root) and path.exists(), f"{name}: invalid repository link: {link}")
        for literal in ("Feather-unsigned.ipa.sha256", "Feather-unsigned.verification.json",
                        "shasum -a 256 -c Feather-unsigned.ipa.sha256",
                        "make SIGNING=unsigned iphoneos", "packages/Feather-unsigned.ipa"):
            require(literal in content, f"{name}: missing current build or verification instruction")
    plan = subprocess.check_output(["make", "-n", "SIGNING=unsigned", "iphoneos"], cwd=root, text=True)
    require("Scripts/prepare-performance.sh" in plan and "CODE_SIGNING_ALLOWED=NO" in plan and
            'Scripts/package-local.py iphoneos "unsigned"' in plan, "README command no longer selects the unsigned packager")

if __name__ == "__main__":
    check()
    print("PASS: English and Chinese landing pages, local links, artifact names and unsigned Makefile route")
