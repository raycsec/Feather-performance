#!/usr/bin/env python3
"""Lint the user-visible feature catalogs shared by Feather and its Activity extension.

Run on Linux/macOS with Python 3, no network, Xcode, dependencies or translation model.
This test validates structure, not the linguistic correctness of a translation.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
LANGS = "ar cs de es fr id it ja ko lt pl ru tr vi zh-Hans".split()
CATALOGS = [
    "SharedProgress/TaskProgress.xcstrings",
    *["Feather/Resources/" + x + ".xcstrings" for x in [
        "JobIssues", "SigningReview", "SigningRoutes", "ExternalDocuments", "StoreStartup", "Attribution"
    ]],
]
# These terms are genuinely identical in the named languages. Do not permit a
# whole English UI sentence simply because it contains a product name.
IDENTICAL = {
    "%@ bytes": {"es"}, "%@/s": set("cs de es fr it lt pl".split()),
    "Details": {"de"}, "Installation": {"de", "fr"},
    "Incompatible": {"es", "fr"},
}
# Source-owned identifiers and file formats. Only exact *tokens* trigger this
# rule; e.g. an English sentence containing 'application' does not contain '.app'.
TECH = ["PKCS#12", "Info.plist", "Payload", "iOS", "Feather", "TLS", "localhost",
        "UUID", "SHA-256", "HealthKit", "iCloud", "Xcode", "ZIP", "IPA", "DER", "CMS"]
FORMAT = re.compile(r"%(?:(\d+)\$)?(?:[-+ 0#]*\d*(?:\.\d+)?)(hh|ll|h|l|z|t|L)?([@dDiuUxXoOfFeEgGcsSp%])")
def formats(s):
    """Index/type pairs, allowing a *correct* explicit argument reordering."""
    i, fmt = 0, []
    for m in FORMAT.finditer(s):
        pos, length, conv = m.groups()
        if conv == "%":
            fmt.append((0, "%%"))
            continue
        i += 1
        fmt.append((int(pos) if pos else i, (length or "") + conv))
    return Counter(fmt)
def unique_pairs(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise ValueError("duplicate JSON key: " + repr(k))
        out[k] = v
    return out
def main(root):
    issues, count = [], 0
    for rel in CATALOGS:
        obj = json.loads((root / rel).read_text(encoding="utf-8"), object_pairs_hook=unique_pairs)
        if obj.get("sourceLanguage") != "en": issues.append(rel + ": unexpected source language")
        for key, row in obj["strings"].items():
            local = row.get("localizations", {})
            en = local.get("en", {}).get("stringUnit", {}).get("value", key)
            if not en or (key.startswith(("document.", "capacity.")) and en == key):
                issues.append(f"{rel}: {key!r}: missing English value for semantic key")
            for lang in LANGS:
                unit = local.get(lang, {}).get("stringUnit", {})
                val = unit.get("value")
                bad = None
                if not isinstance(val, str) or not val.strip() or unit.get("state") != "translated":
                    bad = "missing, blank, or not translated"
                elif formats(val) != formats(en):
                    bad = f"argument index/type mismatch: {formats(en)} vs {formats(val)}"
                elif val == en and lang not in IDENTICAL.get(en, ()):
                    bad = "English source copied without documented reason"
                elif any(chr(i) in val for i in [0, 0x202D, 0x202E, 0xFFFD]):
                    bad = "unexpected control/Unicode replacement"
                else:
                    if lang != "zh-Hans":
                        for token in TECH:
                            if token in en and token not in val:
                                bad = f"missing source technical identifier {token}"
                                break
                if bad: issues.append(f"{rel} {lang} {key!r}: {bad}")
                else: count += 1
        print(f"{Path(rel).stem}: {len(obj['strings'])} keys")
    if issues:
        for issue in issues: print(issue, file=sys.stderr)
        return 1
    print(f"PASS: {count} individual feature translations in {len(LANGS)} non-English locales")
    return 0
if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=ROOT, help="checkout to inspect")
    sys.exit(main(parser.parse_args().root))
