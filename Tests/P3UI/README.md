# P3: native local Files directory acceptance (additive, not yet device evidence)

**Workflow integration.** In the P3 revision's public-only `p2_release_picker` job,
keep every original action and duration. Add `id: release_ui_build` to the
existing `bash Tests/P2UI/run.sh build` step, extend the job cap from 100 to 143
minutes, and append `steps.part` **after** its existing artifact upload. Add
`python3 -B Tests/P3UI/test_gate.py` to the portable suite. Nothing here modifies
the frozen P2 branch, re-dispatches a run, needs credentials or allocates a paid
runner. The original ZIP picker, other suite and artifacts are not replaced.

* P2 runs first and keeps all of its budget/result. After that, P3 extends only
  the already generated disposable UITest source, using the same Release build
  settings, project, derived data, dependency resolution and standard Intel host.
  A short incremental build-for-testing compiles the additional method. The
  complete Feather.app file/permission/symlink inventory must match its pre-build
  digest; mutable format timestamps are not asserted. The P3 test runs against a
  different new simulator, not a reset of the P2 container. A first-case failure
  does not prevent P3 if the shared build succeeded; nor can P3 make P2 green.
* Xcode compiles our tiny inert UIKit program for iPhoneOS and an independent
  nested arm64 dylib/framework. Two distinct generated app folders, IDs and
  marker files keep the discarded and saved selections unambiguous. These are
  document data only: no signing identity, provisioning, install or launch of
  either input. A separate inert local **simulator-only** shelf app (ad-hoc
  simulator signature, no app group) publishes them in its own Documents.
  The AUT gets no input path, test switch, bookmark, service or fake delegate.
* Library → **App folder in Files** → **Choose an app folder** presents the
  native folder picker. On My iPhone → Feather Test Shelf → a named parent
  containing exactly one .app and a distinct, ordinary read-only location
  landmark. The test never selects the landmark. A parent Open requires both
  its actual navigation breadcrumb and that parent's visible landmark; there is
  no global Open. A directly selected package or parent must return the
  expected .app name and bundle ID in Feather. Separate fixed diagnostics report
  which landmark, control or delivery observation was unavailable.
  First require no usable identity, no existing-signature action, and the
  full-copy switch visibly OFF. Forget the selection without authorizing any
  work, close, terminate/relaunch, and verify no row. Repeat on a different
  named parent; explicitly **Import to library**. Verify success and the one
  actionable persistent row after restart. No Sign/Install/OTA action is tapped.
* The host re-resolves **both** distinct containers. It compares both complete
  readonly source inventories (including file SHA-256, size, mode and mtime);
  verifies exactly one Imported row, no Signed row, and one linked immutable
  generation; and streams all entries through the production verified CAS
  reader independently of the app UI. The observer compares *every* path, mode,
  mtime (seconds in the stream interface), size and file SHA to the saved input,
  including the real nested executable. This is a read-only stream comparison,
  **not** a claim that writable on-disk materialization, signing or installation
  succeeded. No duplicate .app or IPA is created for that audit.
* A pass requires exactly the separate named method in its own successful
  xcresult. Only bounded JSON is published. This measures **local simulator**
  Files. It shows authorization was not granted for full fallback, not the
  absence of every transient write. It does not test cancellation of an
  in-flight signing job, bookmark durability after relaunch, third-party/cloud
  providers, external drives, real scope revocation, APFS cloning, virtual OTA,
  or valid signing/install/launch on a physical iPhone.

Local: `python3 -B Tests/P3UI/test_gate.py`. These non-Apple checks use generated
metadata-shaped byte shells only, call the real C external capture and stream
reader, and inject changes to source, row, object, method and product. Only an
actual successful Apple job for the claimed SHA is evidence for the UI.
