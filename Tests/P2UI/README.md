# Small Release picker gate (additive)
Append `job.part` under `jobs:` in the public fork's existing performance workflow.
Retain the original two broader simulator cases, guards, reporting and artifact.
This job needs the original `ios` job, not a cached package or a separately dispatched
run; the default scope of download-artifact is the current workflow run. It validates
the producer's exact source SHA, size, digest and unsigned report. The device IPA stays
on the runner; it is neither installed nor selected. Only the generated 66,699-byte
ZIP is seeded, in Documents on a newly created simulator; no user files/keys/accounts.

This XCTest uses an ephemeral copy of the normal project, Release build configuration
and the pinned real simulator dependencies. It compiles the unchanged native-picker
helpers and a same-file extension into the test bundle, selects **one** new method,
and requires that exact passed method in xcresult. No changes to app/test sources,
no direct document-open, simulated callbacks or path injection. Separate build/test
budgets; timeout, skip, wrong method, missing measured value, receipt/row mismatch
or mere simulator unavailability all fail. No automatic retry or Debug substitute.

Credits means the actual Credits **section on About**, not a separate destination.
The English UI checks the contributor buttons and listed promotion terms on visited
Settings/About surfaces, then rechecks Get Info/Sign/no Install on the exact row
after actual process termination and restart. The separate producer's packaged
localization/promotion audit covers the device IPA. Neither is a third-party traffic
audit, a physical iPhone test, nor evidence for the older broad suites.
The independent observer reopens the active container after XCTest, not its original
preinstall path. Only a bounded JSON is uploaded on success; not the xcresult,
screenshot, ZIP, receipt, database, container or diagnostic log.

Offline: `python3 -B Tests/P2UI/test_gate.py`. A Linux fixture or Swift parse pass is
not an Apple pass. Do not report simulator success without the matching CI job.
