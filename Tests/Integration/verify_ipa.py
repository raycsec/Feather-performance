#!/usr/bin/env python3
"""Check the layout of this branch's locally generated CI IPA. Not a trust verifier."""
import plistlib
import stat
import sys
import zipfile
from pathlib import PurePosixPath

HOST = "Payload/Feather.app"
WIDGET = HOST + "/PlugIns/FeatherActivity.appex"


def require(value, message):
    if not value:
        raise ValueError(message)


def verify(path):
    with zipfile.ZipFile(path) as ipa:
        names = ipa.namelist()
        require(len(set(names)) == len(names), "duplicate ZIP member")
        for name in names:
            parts = name.rstrip("/").split("/")
            require(parts[0] == "Payload" and not {"..", ".", ""}.intersection(parts)
                    and "\\" not in name, "unexpected ZIP member: " + name)
            require(len(parts) < 2 or parts[1] == "Feather.app", "unexpected Payload item: " + name)
            leaf = parts[-1].lower()
            require(not leaf.endswith((".p12", ".pfx", ".pem", ".mobileprovision", ".provisionprofile", ".key"))
                    and leaf not in {"server.crt", "cert.json"}, "unexpected credential file: " + name)
            if ".appex" in name:
                require(name.rstrip("/") == WIDGET or name.startswith(WIDGET + "/"), "unexpected extension: " + name)
        require(ipa.testzip() is None, "ZIP integrity error")

        def bundle(folder, minimum, package_type):
            data = plistlib.loads(ipa.read(folder + "/Info.plist"))
            require(data["CFBundlePackageType"] == package_type, "wrong package type: " + folder)
            require(data["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "not an iPhoneOS build: " + folder)
            require(data["MinimumOSVersion"] == minimum, "incorrect deployment target: " + folder)
            exe = data["CFBundleExecutable"]
            require(exe and exe == PurePosixPath(exe).name, "bad executable name")
            info = ipa.getinfo(folder + "/" + exe)
            require(info.file_size and (info.external_attr >> 16) & stat.S_IXUSR, "executable missing mode or data")
            require(ipa.getinfo(folder + "/_CodeSignature/CodeResources").file_size, "missing signature envelope")
            return data

        host = bundle(HOST, "16.0", "APPL")
        widget = bundle(WIDGET, "16.1", "XPC!")
        require(host.get("NSSupportsLiveActivities") is True, "host did not opt into Live Activities")
        require(widget["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension",
                "not a WidgetKit extension")
        require(widget["CFBundleIdentifier"] == host["CFBundleIdentifier"] + ".activity",
                "extension identifier does not match host")
        for key in ("CFBundleVersion", "CFBundleShortVersionString"):
            require(host[key] and widget[key] == host[key], "version mismatch: " + key)


if __name__ == "__main__":
    verify(sys.argv[1])
    print("IPA layout and CRC verified; this alone does not verify signatures or installability.")
