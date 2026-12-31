#!/usr/bin/env python3
"""Static project contract, runnable without an Apple SDK. Not a device test."""
import json
import plistlib
import re
from pathlib import Path

root = Path(__file__).resolve().parents[2]
p = (root / "Feather.xcodeproj/project.pbxproj").read_text()
host = plistlib.loads((root / "Feather/Resources/Info.plist").read_bytes())
widget = plistlib.loads((root / "FeatherActivity/Info.plist").read_bytes())
assert host["NSSupportsLiveActivities"] is True
assert "$(PRODUCT_BUNDLE_IDENTIFIER).userTask.*" in host["BGTaskSchedulerPermittedIdentifiers"]
assert "audio" not in host["UIBackgroundModes"]
assert widget["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
# iOS arm64 and simulators share the 'ios' build-file/dependency platform filter;
# Catalyst has its own filter and must not embed an unavailable extension.
assert re.search(r"isa = PBXBuildFile; fileRef = \w+ /\* FeatherActivity.appex \*/; platformFilter = ios;", p)
assert re.search(r"isa = PBXTargetDependency;\s*platformFilter = ios;", p)
assert p.count("FA1100000000000000000008 /* SharedProgress */,") == 3
assert p.count("IPHONEOS_DEPLOYMENT_TARGET = 16.1;") == 2
assert p.count("IPHONEOS_DEPLOYMENT_TARGET = 16.0;") == 2
assert 'dstSubfolderSpec = 13;' in p and 'productType = "com.apple.product-type.app-extension";' in p
widget_ui = (root / "FeatherActivity/FeatherActivity.swift").read_text()
for mode in (".leading", ".trailing", ".bottom", "compactLeading:", "compactTrailing:", "minimal:"):
    assert mode in widget_ui, mode
assert "LockScreenTask(" in widget_ui
for file in ["SharedProgress/TaskProgress.xcstrings", "Feather/Resources/Localizable.xcstrings"]:
    json.loads((root / file).read_bytes())
# New localized reasons live in a separate table; untranslated system locales
# fall back to the meaningful English key. No token/raw NSError in error views.
issue_catalog = json.loads((root / "Feather/Resources/JobIssues.xcstrings").read_bytes())
assert issue_catalog["sourceLanguage"] == "en"
for file in ["Feather/Backend/Diagnostics/DiagnosticReason.swift", "Feather/Views/Jobs/JobIssueView.swift",
             "Feather/Views/Settings/Diagnostics/DiagnosticsView.swift", "Feather/Backend/Diagnostics/DiagnosticEvent.swift", "Feather/Views/Library/LibraryEvidenceView.swift"]:
    for key in re.findall(r'issueText\("([^"]+)"\)', (root / file).read_text()):
        translation = issue_catalog["strings"][key]["localizations"]["zh-Hans"]["stringUnit"]
        assert translation["state"] == "translated" and translation["value"].strip()
for file in ["Feather/Views/Jobs/JobProgressViews.swift","Feather/Views/Library/Install/InstallProgressView.swift",
             "Feather/Views/Library/SignFromFilesView.swift", "Feather/Views/Signing/SigningView.swift"]:
    source = (root / file).read_text()
    assert "JobIssueView(" in source and "error.localizedDescription" not in source, file
assert "error.localizedDescription" not in (root / "Feather/Backend/Installer/InstallSession.swift").read_text()
print("PASS: localized failure disclosure boundaries and complete Simplified Chinese issue table")
print("PASS: static extension metadata, platform filters, target membership and UI modes")

assert ".showingJobProgress()" in (root / "Feather/Views/Signing/SignatureReviewView.swift").read_text().split("struct SignatureReviewSheet",1)[1]
