#!/usr/bin/env python3
"""Check the layout of this branch's locally generated CI IPA. Not a trust verifier."""
import plistlib
import stat
import sys
import zipfile
from pathlib import PurePosixPath
from macho import inspect

HOST = "Payload/Feather.app"
WIDGET = HOST + "/PlugIns/FeatherActivity.appex"


def require(value, message):
    if not value:
        raise ValueError(message)


def verify(path, *, unsigned=False):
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
            if unsigned:
                require(not {"_codesignature","coderesources"}.intersection(p.lower() for p in parts),
                        "signature envelope in unsigned IPA: " + name)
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
            if not unsigned:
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
        if unsigned:
            images={}; executables=set()
            for member in ipa.infolist():
                if member.is_dir():continue
                with ipa.open(member) as stream:
                    slices=inspect(stream,member.file_size)
                if slices:
                    require(not any(s["has_lc_code_signature"] for s in slices),"LC_CODE_SIGNATURE in " + member.filename)
                    images[member.filename] = [s["cpu"] for s in slices]
                    if any(s["cpu"] == 0x100000c and s["filetype"] == 2 for s in slices):executables.add(member.filename)
            for folder,info in ((HOST,host),(WIDGET,widget)):
                name=folder+"/"+info["CFBundleExecutable"]
                require(name in executables,"missing arm64 executable Mach-O in " + name)
            return dict(signing="unsigned",profiles=0,signature_envelopes=0,load_command_signatures=0,
                        images=images,host=host["CFBundleIdentifier"],widget=widget["CFBundleIdentifier"],
                        version=host["CFBundleShortVersionString"],build=host["CFBundleVersion"],
                        host_min_os=host["MinimumOSVersion"],widget_min_os=widget["MinimumOSVersion"],
                        widgetkit=True,live_activities=True)


if __name__ == "__main__":
    import argparse,json
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa");parser.add_argument("--unsigned", action="store_true")
    args=parser.parse_args();summary=verify(args.ipa,unsigned=args.unsigned)
    if args.unsigned:print(json.dumps(summary,sort_keys=True))
    else:print("IPA layout and CRC verified; this alone does not verify signatures or installability.")
