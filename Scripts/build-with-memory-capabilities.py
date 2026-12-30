#!/usr/bin/env python3
"""Local Apple Development provisioning only. Never imports/exports identities or modifies a profile."""
import argparse
import datetime as dt
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[1]
MEMORY = ("com.apple.developer.kernel.increased-memory-limit",
          "com.apple.developer.kernel.extended-virtual-addressing")


class Refused(ValueError):
    pass


def require(ok, message):
    if not ok:
        raise Refused(message)


def inspect(p, team, ident, host, now):
    require(isinstance(p, dict), "Not a profile.")
    e = p.get("Entitlements")
    require(isinstance(e, dict), "No profile entitlements.")
    require("iOS" in p.get("Platform", []) and team in p.get("TeamIdentifier", [])
            and e.get("com.apple.developer.team-identifier") == team, "Profile platform or team mismatch.")
    require(any(e.get("application-identifier") == str(prefix) + "." + ident
                for prefix in p.get("ApplicationIdentifierPrefix", [])), "Expected explicit matching App ID.")
    require(isinstance(p.get("ExpirationDate"), dt.datetime) and isinstance(p.get("CreationDate"), dt.datetime)
            and p["CreationDate"] <= now < p["ExpirationDate"], "Invalid profile validity interval.")
    require(e.get("get-task-allow") is True and p.get("ProvisionedDevices") and p.get("DeveloperCertificates")
            and not p.get("ProvisionsAllDevices"), "Expected an Apple Development device profile.")
    require(all(e.get(k) is True for k in MEMORY) if host else all(k not in e for k in MEMORY),
            "Host must authorize both Boolean claims; neither belongs on the widget.")
    try:
        return str(uuid.UUID(p["UUID"])).upper()
    except (KeyError, ValueError, TypeError, AttributeError):
        raise Refused("Invalid profile UUID.") from None


def inspect_pair(host, widget, team, bundle, now):
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Expected a team ID.")
    require(re.fullmatch(r"(?:[A-Za-z0-9-]+\.)+[A-Za-z0-9-]+", bundle), "Expected an explicit host bundle ID.")
    h = inspect(host, team, bundle, True, now)
    w = inspect(widget, team, bundle + ".activity", False, now)
    require(h != w and set(host["ProvisionedDevices"]).intersection(widget["ProvisionedDevices"])
            and set(host["DeveloperCertificates"]).intersection(widget["DeveloperCertificates"]),
            "Profiles must be distinct and permit a common development identity and device.")
    return h, w


def decode(path):
    require(path.is_file() and path.suffix == ".mobileprovision" and path.stat().st_size < 8_000_000,
            "Select an Apple-issued .mobileprovision file.")
    proc = subprocess.run(["/usr/bin/security", "cms", "-D", "-i", str(path)], capture_output=True)
    require(proc.returncode == 0, "Apple CMS decoder rejected the profile.")
    return plistlib.loads(proc.stdout)  # Local field checks, not a platform trust decision.


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--team", required=True)
    cli.add_argument("--bundle-id", required=True)
    cli.add_argument("--host-profile", required=True, type=Path)
    cli.add_argument("--widget-profile", required=True, type=Path)
    cli.add_argument("--check-only", action="store_true")
    cli.add_argument("--derived-data", type=Path)
    a = cli.parse_args()
    require(sys.platform == "darwin", "Run locally on your signing Mac. CI does not process real profiles.")
    hp, wp = a.host_profile.resolve(), a.widget_profile.resolve()
    h, w = inspect_pair(decode(hp), decode(wp), a.team, a.bundle_id,
                        dt.datetime.now(dt.timezone.utc).replace(tzinfo=None))
    if a.check_only:
        print("Profile fields match. Xcode and the device still validate authorization.")
        return
    require(a.derived_data, "Specify a local derived-data directory outside the checkout.")
    out = a.derived_data.resolve()
    require(out != ROOT and ROOT not in out.parents and out not in ROOT.parents, "Choose a separate derived-data directory.")
    base = plistlib.loads((ROOT / "Feather/Supporting Files/Feather.entitlements").read_bytes())
    require(base == {"get-task-allow": True}, "Default host claims changed; review this opt-in configuration.")
    with tempfile.TemporaryDirectory(prefix="FeatherHostSigning-") as tmp:
        request = Path(tmp) / "Host.entitlements"
        request.write_bytes(plistlib.dumps({**base, **dict.fromkeys(MEMORY, True)}))
        request.chmod(0o600)
        subprocess.run(["/usr/bin/xcodebuild", "-project", "Feather.xcodeproj", "-scheme", "Feather",
                        "-configuration", "Release", "-destination", "generic/platform=iOS",
                        "-derivedDataPath", str(out), "-onlyUsePackageVersionsFromResolvedFile",
                        "CODE_SIGNING_ALLOWED=YES", "CODE_SIGNING_REQUIRED=YES", "CODE_SIGN_STYLE=Manual",
                        "CODE_SIGN_IDENTITY=Apple Development", "AD_HOC_CODE_SIGNING_ALLOWED=NO",
                        "DEPLOYMENT_LOCATION=NO", "DEVELOPMENT_TEAM=" + a.team,
                        "FEATHER_PRODUCT_BUNDLE_IDENTIFIER=" + a.bundle_id,
                        "FEATHER_DEVICE_HOST_PROFILE=" + h, "FEATHER_DEVICE_WIDGET_PROFILE=" + w,
                        "FEATHER_DEVICE_HOST_ENTITLEMENTS=" + str(request), "build"], cwd=ROOT, check=True)
        app = out / "Build/Products/Release-iphoneos/Feather.app"
        for prod, profile, ident, host in [(app, hp, a.bundle_id, True),
                                            (app / "PlugIns/FeatherActivity.appex", wp, a.bundle_id + ".activity", False)]:
            require(plistlib.loads((prod / "Info.plist").read_bytes()).get("CFBundleIdentifier") == ident,
                    "Unexpected product ID.")
            require((prod / "embedded.mobileprovision").read_bytes() == profile.read_bytes(),
                    "Build did not embed the profile that was checked.")
            p = subprocess.run(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(prod)], capture_output=True)
            require(p.returncode == 0, "Cannot inspect signed claims.")
            claims = plistlib.loads(p.stdout)
            require(all(claims.get(k) is True for k in MEMORY) if host else all(k not in claims for k in MEMORY),
                    "Signed claims do not match requested target.")
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    print("Signed development product inspected; no install or upload performed.")


if __name__ == "__main__":
    try:
        main()
    except Refused as e:
        sys.exit(str(e))
    except (OSError, plistlib.InvalidFileException, TypeError, subprocess.CalledProcessError) as e:
        sys.exit("Build/profile check failed (" + type(e).__name__ + "). No authorization inferred.")
