"""Exact contract for this fork's distributable device IPA, not generic user imports."""
from pathlib import Path
import re
import plistlib
import zipfile

from verify_ipa import HOST, WIDGET, require

RELEASE_ID = "com.raysec.feather"


def configured_release_version():
    # Both Xcode targets inherit this checked in value; do not duplicate it in the packager.
    settings=(Path(__file__).resolve().parents[2]/"Feather.xcconfig").read_text()
    versions=re.findall(r"^FEATHER_PROJECT_VERSION[ \t]*=[ \t]*([^\s/]+)[ \t]*$",settings,re.MULTILINE)
    require(len(versions)==1 and re.fullmatch(r"[0-9]{1,4}\.[0-9]{1,2}\.[0-9]{1,2}", versions[0]),
            "invalid canonical fork release version")
    return versions[0]


def check_plists(host, widget):
    require(host.get("CFBundleIdentifier") == RELEASE_ID, "not the Raysec release host")
    require(widget.get("CFBundleIdentifier") == RELEASE_ID + ".activity", "wrong Live Activity identity")
    expected = configured_release_version()
    for role, info in (("host", host), ("widget", widget)):
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            require(info.get(key) == expected, f"wrong {role} release {key} (expected {expected})")
    require(host.get("BGTaskSchedulerPermittedIdentifiers") == [RELEASE_ID + ".userTask.*", RELEASE_ID + ".inbox.processing"],
            "wrong background task namespace")
    urls = host["CFBundleURLTypes"]
    require(any(row.get("CFBundleURLName") == RELEASE_ID and "feather" in row.get("CFBundleURLSchemes", [])
                for row in urls), "missing namespaced legacy URL handler")
    declared = {row["UTTypeIdentifier"] for row in host["UTExportedTypeDeclarations"]}
    handled = {uti for row in host["CFBundleDocumentTypes"] for uti in row.get("LSItemContentTypes", [])}
    require(declared == {RELEASE_ID + suffix for suffix in (".ipa", ".tipa")} and declared <= handled,
            "document type declarations/handlers do not match")


def check_archive(path):
    with zipfile.ZipFile(path) as archive:
        check_plists(*(plistlib.loads(archive.read(folder + "/Info.plist")) for folder in (HOST, WIDGET)))
