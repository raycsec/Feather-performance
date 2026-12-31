"""Exact contract for this fork's distributable device IPA, not generic user imports."""
import plistlib
import zipfile

from verify_ipa import HOST, WIDGET, require

RELEASE_ID = "com.raysec.feather"


def check_plists(host, widget):
    require(host.get("CFBundleIdentifier") == RELEASE_ID, "not the Raysec release host")
    require(widget.get("CFBundleIdentifier") == RELEASE_ID + ".activity", "wrong Live Activity identity")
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
