#!/usr/bin/env python3
"""Darwin-only integration: own unsigned/signed fixtures, production extractor, codesign and build layout."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

from verify_ipa import verify, require
from unsigned import strip_copy, unsigned, verify_device_architecture

ENTITLEMENTS = Path("Feather/Supporting Files/Feather.entitlements")
WIDGET = Path("PlugIns/FeatherActivity.appex")


def run(*args, **options):
    return subprocess.run([str(x) for x in args], check=True, **options)


def sign(path, entitlements=None):
    args = ["codesign", "--force", "--sign", "-", "--timestamp=none"]
    if entitlements:
        args += ["--entitlements", entitlements, "--generate-entitlement-der"]
    run(*args, path)


def expect_unverified(path):
    result = subprocess.run(["codesign", "--verify", "--strict", str(path)], capture_output=True)
    require(result.returncode != 0, "codesign unexpectedly accepted " + str(path))


def pack(payload, ipa):
    run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--keepParent", payload, ipa)


def extract(tool, ipa, folder):
    folder.mkdir()
    run(tool, "extract", ipa.resolve(), folder.resolve())


def check_fixture(tool, temp):
    # Compile a minimal iPhoneOS executable from OUR text. No external IPAs, identity or profile.
    payload = temp / "Payload"
    toy = payload / "Smoke.app"
    toy.mkdir(parents=True)
    source = temp / "smoke.c"
    source.write_text("int main(void) { return 0; }\n")
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path", capture_output=True, text=True).stdout.strip()
    run("xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios16.0", "-isysroot", sdk,
        "-Wl,-no_adhoc_codesign", source, "-o", toy / "Smoke")
    verify_device_architecture(toy / "Smoke")
    absent = subprocess.run(["xcrun", "lipo", str(toy / "Smoke"), "-verify_arch", "x86_64"], capture_output=True)
    require(absent.returncode != 0, "architecture check accepted a missing x86_64 slice")
    (toy / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier="org.example.featherci.smoke", CFBundleExecutable="Smoke", CFBundleName="Smoke",
        CFBundlePackageType="APPL", CFBundleVersion="1", CFBundleShortVersionString="1.0",
        CFBundleSupportedPlatforms=["iPhoneOS"], MinimumOSVersion="16.0")))
    (toy / "sentinel.bin").write_bytes(bytes(range(256)))

    for mode in ("unsigned", "adhoc"):
        if mode == "adhoc":
            sign(toy)
        path = temp / (mode + ".ipa")
        pack(payload, path)
        found = temp / mode
        extract(tool, path, found)
        recovered = found / "Payload" / "Smoke.app"
        require((toy / "Smoke").read_bytes() == (recovered / "Smoke").read_bytes(), "fixture executable changed")
        if mode == "unsigned":
            expect_unverified(recovered)
        else:
            run("codesign", "--verify", "--strict", recovered)
            (recovered / "sentinel.bin").write_bytes(b"changed AFTER signing")
            expect_unverified(recovered)
            stripped = temp / "reversed" / "Smoke.app"
            stripped.parent.mkdir()
            run("ditto", "--norsrc", "--noextattr", toy, stripped)
            _, images, changed = strip_copy(stripped)
            require(changed == ["Smoke"] and not images["Smoke"][0]["has_lc_code_signature"],
                    "our actual Apple ad-hoc fixture was not stripped")
            require(not (stripped/"_CodeSignature").exists() and (stripped/"sentinel.bin").read_bytes() == bytes(range(256)),
                    "fixture envelope survived or resource changed")
            expect_unverified(stripped)
            run("codesign", "--verify", "--strict", toy)  # source is still signed, proving copy isolation


def check_product(tool, source, settings, ipa, temp):
    # Inspect Xcode's effective *Release/iPhoneOS* setting instead of silently using a different file.
    resolved = [x["buildSettings"] for x in json.loads(settings.read_text()) if x["target"] == "Feather"]
    require(len(resolved) == 1 and Path(resolved[0]["CODE_SIGN_ENTITLEMENTS"]).resolve() == ENTITLEMENTS.resolve(),
            "unexpected Release host entitlement binding (check iPhoneOS vs Catalyst)")
    expected = plistlib.loads(ENTITLEMENTS.read_bytes())
    require(not any(k.startswith("com.apple.security.") for k in expected), "Catalyst entitlement on iPhoneOS")
    payload = temp / "Payload"
    payload.mkdir()
    app = payload / "Feather.app"
    run("ditto", "--norsrc", "--noextattr", source, app)
    ext = app / WIDGET
    require(ext.is_dir(), "widget not embedded in built app")
    # Only nested code from this build, inside-out. Resource-only SPM bundles are not signed separately.
    nested = (p for p in app.rglob("*") if "Frameworks" in p.relative_to(app).parts
              and p.suffix in {".framework", ".dylib"} and not p.is_symlink())
    for item in sorted(nested, key=lambda p: len(p.parts), reverse=True):
        sign(item)
    sign(ext)
    sign(app, ENTITLEMENTS)

    require(not ipa.exists(), "refuse to overwrite " + str(ipa))
    # Publish through the same production writer as export, then validate with Python's independent ZIP implementation.
    run(tool, "write", app.resolve(), ipa.resolve(), "1")
    verify(ipa)
    # Exercise actual production extraction; inspect what a consumer gets, not the staging tree.
    extracted = temp / "extracted"
    extract(tool, ipa, extracted)
    checked = extracted / "Payload" / "Feather.app"
    for bundle, wanted in ((checked / WIDGET, {}), (checked, expected)):
        run("codesign", "--verify", "--deep", "--strict", bundle)
        raw = run("codesign", "--display", "--entitlements", "-", "--xml", bundle, stdout=subprocess.PIPE).stdout
        actual = plistlib.loads(raw) if raw.strip() else {}
        forbidden = {"com.apple.developer.kernel.increased-memory-limit",
                     "com.apple.developer.kernel.extended-virtual-addressing"}
        require(not forbidden.intersection(actual), "default product gained optional memory entitlement: " + str(bundle))
        require(actual == wanted, "unexpected entitlements after round-trip: " + str(bundle))
        exe = bundle / plistlib.loads((bundle / "Info.plist").read_bytes())["CFBundleExecutable"]
        verify_device_architecture(exe)
    print("Ad-hoc integrity and entitlements verified after production extraction; NO profile or device test.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("extractor", type=Path)
    tasks = parser.add_subparsers(dest="task", required=True)
    tasks.add_parser("fixtures")
    for name in ("adhoc-check", "unsigned-product"):
        target = tasks.add_parser(name)
        target.add_argument("app", type=Path)
        target.add_argument("build_settings", type=Path)
        if name == "unsigned-product":
            target.add_argument("output_ipa", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="feather-ci-") as scratch:
        folder=Path(scratch).resolve()
        if args.task == "fixtures":
            check_fixture(args.extractor.resolve(), folder)
        elif args.task == "adhoc-check":
            check_product(args.extractor.resolve(), args.app, args.build_settings, folder/"temporary-adhoc-only.ipa", folder)
        else:
            unsigned(args.extractor.resolve(), args.app, args.build_settings, args.output_ipa.resolve(), folder)
