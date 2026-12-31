# Feature localization checks

The app and Live Activity share task progress labels. Four additional runtime tables cover job errors and recovery, signing permissions, signing routes, and external-document diagnosis. On this revision, each of those tables covers the English source language plus Arabic, Czech, German, Spanish, French, Indonesian, Italian, Japanese, Korean, Lithuanian, Polish, Russian, Turkish, Vietnamese, and Simplified Chinese. No extra marketing locale was invented.

| Feature catalog | English source keys | Explicit non-English values |
|---|---:|---:|
| TaskProgress | 78 | 1,170 |
| JobIssues | 162 | 2,430 |
| SigningReview | 85 | 1,275 |
| SigningRoutes | 30 | 450 |
| ExternalDocuments | 15 | 225 |
| Total | 370 | 5,550 |

Compared with the phase-two baseline at 24744d8, the 14 non-English/non-Simplified-Chinese languages add 5,130 values to the five tables (5,180 cells including 50 that already existed). All existing source keys and translations are retained. Some short words (for example, *Installation* in French) legitimately match English. The explicit allowlist is narrow; copying untranslated English prose does not pass.

Run on any machine with Python 3, from the repository root:

```sh
python3 Tests/Localization/check_feature_catalogs.py
python3 -m unittest discover -s Tests/Localization -p 'test_*.py'
python3 Tests/Activity/verify.py
```

The gate detects duplicate JSON keys, missing semantic English sources, missing/blank/non-translated units, unexpected copied English, invalid formatting argument types/indexes, corrupt characters and missing key technical identifiers. Its negative fixtures delete a locale, change a format type, drop a technical term, or copy an English label. These are language-aware safeguards, not an automated proof of translation quality. The records were authored and reviewed against their feature semantics; there was no independent native-speaker review, visual RTL layout check on physical hardware, nor an Apple compiler run by the localization worker. The device/simulator build gate remains separate. A trial of an offline translation engine produced misleading terminology and **none of those trial outputs were used in the catalogs**. No localization service receives runtime strings, and no new SDK or model ships in the app.

The older mixed-coverage upstream `Localizable.xcstrings` is not a sixth 100%-complete table here. Scope the main-catalog feature delta against the upstream baseline separately; neither this test nor these counts certify inherited translations, unlocalized literals at call sites, or device UX.
