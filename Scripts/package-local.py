#!/usr/bin/env python3
"""Package only the local Xcode Release product: no identity, profile or network access."""
import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

# Repository-local verifier also exercised by the generic iPhoneOS CI gate.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Tests/Integration"))
from unsigned import apple_reports_unsigned, strip_copy, verify_local_archive


def run(*args):
    subprocess.run([str(arg) for arg in args], check=True)


def order(app):
    """Frameworks (including extension dependencies), then their enclosing extensions."""
    candidates = (
        path for path in app.rglob("*") if not path.is_symlink() and (
            (path.suffix in {".framework", ".dylib"} and "Frameworks" in path.relative_to(app).parts)
            or (path.suffix == ".appex" and "PlugIns" in path.relative_to(app).parts)
        )
    )
    return sorted(candidates, key=lambda p: (-len(p.parts), str(p)))


def sign(path, entitlements=None):
    args = ["codesign", "--force", "--sign", "-", "--timestamp=none"]
    if entitlements:
        args.extend(["--entitlements", entitlements, "--generate-entitlement-der"])
    run(*args, path)
    run("codesign", "--verify", "--strict", path)


def package(platform, mode):
    ios = platform == "iphoneos"
    root = Path(__file__).resolve().parents[1]
    product = root / "_build" / platform / "Build/Products" / f"Release-{platform}" / "Feather.app"
    packages = root / "packages"
    packages.mkdir(exist_ok=True)
    # Stage privately, so partial archives never replace the previous product.
    with tempfile.TemporaryDirectory(prefix=".pack-", dir=packages) as tmp:
        payload = Path(tmp) / "Payload"
        payload.mkdir()
        app = payload / "Feather.app"
        run("ditto", "--norsrc", "--noextattr", product, app)
        if ios and not (app / "PlugIns/FeatherActivity.appex").is_dir():
            raise ValueError("Xcode product is missing the Live Activity extension")
        for file in app.rglob("*"):
            if file.name in {"server.pem", "server.crt", "commonName.txt", "private-key.pem"} or file.suffix.lower() in {
                ".p12", ".pfx", ".mobileprovision", ".provisionprofile"
            }:
                raise ValueError(f"Refusing to package credential/provisioning material: {file.name}")
        if mode == "adhoc":
            for item in order(app):
                sign(item)
            name = "Feather.entitlements" if ios else "Feather-Catalyst.entitlements"
            sign(app, root / "Feather/Supporting Files" / name)
            run("codesign", "--verify", "--deep", "--strict", app)
        elif mode == "unsigned":
            strip_copy(app)
            for bundle in ([app, app/"PlugIns/FeatherActivity.appex"] if ios else [app]):
                apple_reports_unsigned(bundle)
        else:
            raise ValueError("unrecognized packaging mode")
        # No writes to app after the host is signed. No certificates or profiles are installed.
        archive_name = "Feather.ipa" if ios else "Feather_Catalyst.zip"
        if mode == "unsigned":
            archive_name = "Feather-unsigned.ipa" if ios else "Feather_Catalyst-unsigned.zip"
        archive = Path(tmp) / archive_name
        run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", payload if ios else app, archive)
        if mode == "unsigned":
            verify_local_archive(archive, app, ios)
        target = packages / archive.name
        archive.replace(target)
        print(f"{target.name}: {mode}, unprovisioned; this is not a device install test.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=["iphoneos", "maccatalyst"])
    parser.add_argument("mode", choices=["adhoc", "unsigned"])
    args = parser.parse_args()
    package(args.platform, args.mode)
