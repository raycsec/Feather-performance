#!/usr/bin/env python3
"""Check the standalone ExternalApp catalog without invoking Xcode."""
import json
import re
import unicodedata
from pathlib import Path

root = Path(__file__).resolve().parents[2]
resources = root / "Feather" / "Resources"
new = json.loads((resources / "ExternalApp.xcstrings").read_text(encoding="utf-8"))
baseline = json.loads((resources / "ExternalDocuments.xcstrings").read_text(encoding="utf-8"))
locales = set().union(*(entry["localizations"] for entry in baseline["strings"].values()))
assert locales == {"ar", "cs", "de", "en", "es", "fr", "id", "it", "ja", "ko", "lt", "pl", "ru", "tr", "vi", "zh-Hans"}
diagnostics = {
    "This app contains an unsupported filename or two names that differ only in case. This version accepts portable ASCII names.",
    "Unsupported bundle structure or metadata. Choose a complete build with a readable Info.plist and bundle identifier.",
    "An executable or library is missing or unsupported. Choose a complete arm64 iOS device build.",
    "Feather found signs of protected or store-distributed content. Ask the developer for a development build.",
    "Direct installation needs a signed build with its provisioning profile. Choose a signed build or sign your own app.",
}
expected = diagnostics | {
    "Keep the source connected. If streaming is unsupported, turn it off to create a temporary IPA. iOS still needs installation space.",
    "Experimental: stream without a temporary IPA (local OTA only)",
    "Streaming package ready (installation not confirmed)",
    "App folder in Files",
    "Choose an app folder",
    "Choose again",
    "Import to library",
    "Use once",
    "Keep existing signature",
    "Sign with my identity",
    "Use only an app you own or have permission to sign.",
    "The original folder stays read-only. Temporary output may require additional space.",
    "The folder changed or access expired. Choose it again.",
    "Unsupported app folder",
    "Not enough space for temporary output",
    "App imported",
    "Preparing app folder",
    "Temporary IPA ready",
    "Forget selection",
    "Preparing a private copy",
    "Share IPA",
    "Allow a temporary full copy if cloning is unavailable",
    "Cloned bytes",
    "Copied bytes",
    "Install IPA",
    "The selected folder must be an .app or contain exactly one .app.",
    "Could not complete the operation",
}
assert new["sourceLanguage"] == "en"
assert new["version"] == "1.0"
assert set(new["strings"]) == expected

inspection = (root / "Feather/Utilities/ExternalApp/ExternalAppInspection.swift").read_text()
for diagnostic in diagnostics:
    assert f'ExternalAppWords.t("{diagnostic}")' in inspection, diagnostic
for locale in locales:
    assert len({new["strings"][key]["localizations"][locale]["stringUnit"]["value"] for key in diagnostics}) == len(diagnostics), locale

for key, entry in new["strings"].items():
    assert set(entry["localizations"]) == locales, key
    for locale, localized in entry["localizations"].items():
        unit = localized["stringUnit"]
        value = unit["value"]
        assert unit["state"] == "translated", (key, locale)
        assert value.strip() == value and value, (key, locale)
        assert value.count(".app") == key.count(".app"), (key, locale)
        assert value.count("IPA") == key.count("IPA"), (key, locale)
        for literal in ("arm64","iOS","Info.plist"):
            assert value.count(literal) == key.count(literal), (key, locale)
        # None of these strings currently contain interpolation arguments.
        assert not re.search(r"%[a-zA-Z@]|%\d+\$", value), (key, locale)
        assert not any(unicodedata.category(c) in {"So", "Cc"} for c in value), (key, locale)
        if locale == "en":
            assert value == key, key
        else:
            assert value != key, (key, locale)

print(f"PASS: {len(expected)} external app strings × {len(locales)} locales ({len(expected) * len(locales)} translations)")
