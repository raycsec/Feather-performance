# P8: native signing review recovery UI

This **component gate** builds only a new temporary simulator app and its XCTest bundle. It compiles Feather's actual signing review sheet, consent gate, restart barrier, review model, descriptor-based metadata reader and C parser against the **already resolved, pinned OpenSSL simulator framework**. The sheet and buttons are production files, not a picture or a mock of their conditions. The small fixture presenter and its two choices substitute for the real Core Data library/picker. The unrelated global progress overlay is omitted; there is no signer or install action in this target.

From the Review button the test drives a missing PKCS#12, the production “Check again” action (still missing), and “Choose another identity” (no approval). The synthetic holder provides B's freshly generated, correctly paired PKCS#12 **after** its third, blocked report. Only a fourth inspection of the actual file can make confirmation eligible. XCTest checks the specific missing-file explanation (not a guessed lock), the disabled/enabled controls, and explicit consent; a separate read of the temporary app container confirms four ended attempts, three rejections, and only the fourth accepted. The test does **not** certify Keychain recovery, Apple developer trust, app signing, installability, the full library/one-use navigation, a physical-device lock state, or a particular owner's input.

## On the existing Intel simulator job

After the normal resolver has created `$RUNNER_TEMP/spm` on a Mac with Xcode and the iOS 26.2 simulator runtime, run this **independently** of the P2/P3/Activity cases. It may be placed after their existing steps with an explicit condition independent of their pass/fail. Do not run it before those steps if the job's total time is insufficient. It does not launch another remote build or require full Feather recompilation.

```sh
export PATH="$(brew --prefix openssl@3)/bin:$PATH"
python3 -B Tests/ReviewRecoveryUI/run.py \
    --spm "$RUNNER_TEMP/feather-p8-probe-spm" --result "$RUNNER_TEMP/P8-review-ui.json"
```

Budget 15 minutes (new simulator boot and build can overlap; unavailable runtime, budget expiry, one failed/missing/skipped test or bad counters are not evidence of success). On a hosted Mac this is a ceiling, not a promise. The runner creates its **own** simulator, work tree, two-target Xcode project, inert test identity and self-issued CMS; only that simulator is shut down and deleted. Nothing is added to a user's Keychain or profile, no real account is contacted, and no distribution target is changed. Upload **only** the bounded JSON report, not the temporary .app, XCResult, certificate or key. The result must match the candidate/source SHA. Existing results are never overwritten.

Before running the Mac gate, `python3 -B -m unittest discover -s Tests/ReviewRecoveryUI -p 'test_*.py'` exercises synthetic-fixture certificates/CMS, the generated two-target project and the exact-XCResult/counter reader. Those checks and a Swift syntax parse are **not** an Apple simulator pass.

The second independent method uses the **production secure recovery form** and production `CredentialRecovery.prepare/commit`. A fixture with intact local identity + profile and known missing saved credential can open the form. An untouched blank is disabled, one intentionally wrong test input must be rejected with no store write, and the known fixture input may make exactly one add to process-private test memory. The new report is read after the old sheet/worker end. It still takes another explicit confirmation. Nothing goes into the user's Keychain, and the typed field/fixture data is not exported. Both exact passing XCTest method names and their separate app receipts are mandatory; a single passing method cannot satisfy this gate.

The Intel job now prepares [only the pinned simulator framework](../SimulatorProbeInputs/README.zh-CN.md) before this test. The full P2/P3 package graph and same-run product checks remain independent, later steps. No entitlement, certificate or simulator success is inferred from preparing or inspecting the framework.
