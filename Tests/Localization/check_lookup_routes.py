#!/usr/bin/env python3
"""Check literal lookups in production. Dynamic keys/variations require separate tests."""
import json
from pathlib import Path
import re
import sys
from check_feature_catalogs import ROOT, CATALOGS
# Match ordinary, uninterpolated literals. Swift's interpolated/deferred labels
# cannot be soundly resolved with a regex and are not claimed as covered here.
LOOKUPS = [
    ("JobIssues", re.compile(r'\bissueText\(\s*"([^"\\]+)"\s*\)')),
    ("TaskProgress", re.compile(r'\bTaskWords\.(?:text|format)\(\s*"([^"\\]+)"')),
    ("SigningReview", re.compile(r'\bReviewWords\.t\(\s*"([^"\\]+)"')),
    ("SigningRoutes", re.compile(r'\bRouteWords\.text\(\s*"([^"\\]+)"')),
    ("Localizable", re.compile(r'\bNSLocalizedString\(\s*"([^"\\]+)"\s*,\s*comment\s*:')),
    ("Localizable", re.compile(r'\bString\(localized:\s*"([^"\\]+)"\s*\)')),
]
def check(root):
    paths = [root / p for p in CATALOGS] + [root / "Feather/Resources/Localizable.xcstrings"]
    keys = {p.stem: set(json.loads(p.read_text())["strings"]) for p in paths}
    bad, n = [], 0
    for base in ("Feather", "SharedProgress", "FeatherActivity"):
        for src in (root / base).rglob("*.swift"):
            text = src.read_text()
            for table, pattern in LOOKUPS:
                for match in pattern.finditer(text):
                    n += 1
                    if match[1] not in keys[table]:
                        bad.append(f"{src.relative_to(root)}:{1+text.count(chr(10),0,match.start())}: "
                                   f"missing {table} key {match[1]!r}")
    if not n:
        bad.append("No production lookup sites found")
    for line in bad: print(line, file=sys.stderr)
    if not bad: print(f"PASS: {n} literal production lookup sites resolve to the selected catalog")
    return bool(bad)

if __name__ == "__main__":
    sys.exit(check(ROOT))
