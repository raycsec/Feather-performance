"""Check the real startup entrypoints. Native behavior: Tests/StoreStartup/run.sh."""
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
def source(path): return (ROOT / path).read_text()

class StoreStartupPolicy(unittest.TestCase):
    def test_no_reset_or_alternate_store(self):
        loader = source("Feather/Backend/Storage/Startup/SameLibraryStore.swift")
        storage = source("Feather/Backend/Storage/Storage.swift")
        self.assertEqual(loader.count("loadPersistentStores {"), 1)
        self.assertIn("presence.preflight()", loader)
        self.assertIn("presence.confirm(identity:identity)", loader)
        self.assertIn("NSReadOnlyPersistentStoreOption: true", loader)
        self.assertIn("store.url?.standardizedFileURL == expected", loader)
        for token in ("fatalError(", "removeItem(", "destroyPersistentStore", "NSInMemoryStoreType", "/dev/null"):
            self.assertNotIn(token, loader + storage)

    def test_consumers_require_readiness_but_transport_can_receive(self):
        app = source("Feather/FeatherApp.swift")
        self.assertIn("if library.ready", app)
        self.assertIn("LibraryUnavailableView(access: library, deferredOpen: reselectNotice)", app)
        self.assertIn(".onOpenURL(perform: _receiveOpenURL)", app)
        self.assertIn("launchFile = nil; reselectNotice = true", app)
        self.assertIn("guard LibraryAccess.shared.ready", app)
        self.assertIn("LibraryAccess.shared.request(.unlock)", app)
        dl = source("Feather/Backend/Observable/DownloadManager.swift")
        for name in ("private func recoverForeground()", "func begin(_ receipt:", "private func received("):
            section = dl.split(name,1)[1].split("\n    }",1)[0]
            self.assertIn("LibraryAccess.shared.ready", section)
        self.assertIn("try DownloadInbox.shared.receive(", dl)
        self.assertIn("JobCenter.shared.parkInbox(", dl)
        self.assertIn("LibraryAccess.shared.ready", source("Feather/Utilities/InboxProcessingScheduler.swift"))

    def test_granted_background_inbox_waits_for_one_cold_open(self):
        worker = source("Feather/Utilities/InboxProcessingScheduler.swift")
        for token in ("guard active === grant", "access.request(.launch)", "storeAdmission.observe",
                      "clearOpenWait(); storeAdmission.closed()", "LibraryAccess.openAttemptEnded",
                      "self.stop(grant, reason:.backgroundTimeExpired)", "case .admit:"):
            self.assertIn(token, worker)
        self.assertEqual(worker.count("DownloadManager.shared.begin(item"), 1)
        self.assertNotIn("DownloadInbox.shared", worker.split("private func evaluate(")[1].split("private func consume")[0])
        self.assertIn("openAttemptEnded, object: self", source("Feather/Backend/Storage/Startup/LibraryAccess.swift"))

    def test_activity_reconnect_is_separate_from_database_and_secret_recovery(self):
        app=source("Feather/FeatherApp.swift")
        ready=app.split("forName:LibraryAccess.becameReady",1)[1].split("_createPipeline()",1)[0]
        for action in ("HeartbeatManager.setPairingFileResolver", "PrivateMaterialStore.prepare()",
                       "Storage.shared.migrateCertificatePasswords()", "LibraryPayload.recover", "libraryBecameAvailable()"):
            self.assertLess(ready.index("guard LibraryAccess.shared.ready"), ready.index(action))
        init=app.split("_createPipeline()",1)[1].split("return true",1)[0]
        for action in ("JobCenter.shared.bootstrap()", "LibraryAccess.shared.request(.launch)",
                       "_ = DownloadManager.shared", "JobLiveActivity.shared.start()"):
            self.assertIn(action, init)
        dl=source("Feather/Backend/Observable/DownloadManager.swift")
        inventory=dl.split("private func noteActivityInventory(")[1].split("private func reconnect(")[0]
        self.assertIn("token.generation",inventory)
        self.assertNotIn("LibraryAccess.shared.ready",inventory)

    def test_unmounted_library_shows_only_read_only_transfer_state(self):
        view=source("Feather/Views/Library/LibraryUnavailableView.swift").split("private struct LibraryTransferStatus: View")[1]
        for token in ("JobCenter.shared", "JobPaceStore.shared.publicSnapshot(for:job", "JobDisplayView(state:", "JobBar(state:state)"):
            self.assertIn(token,view)
        for forbidden in ("Storage.shared","@FetchRequest","Button(",".onTapGesture","DownloadManager.shared.start"):
            self.assertNotIn(forbidden,view)

    def test_committed_inbox_publication_is_not_discarded_on_missing_or_inaccessible_views(self):
        body=source("Feather/Backend/Observable/DownloadManager.swift").split("if let publication=receipt.publication",1)[1].split("let claim=try await",1)[0]
        self.assertNotIn("hasVersion(",body)
        self.assertNotIn("hasProjection(",body)
        self.assertNotIn("discard(",body)
        for part in ("LegacyVersionLease.acquire", "versionExistsForWrite", "validate(version:", "verifyPublishedInfo(",
                     "try await LibraryPayload.committedImportIdentifier", "try jobs.checkRunning", "jobs.finish(id)",
                     "DownloadInbox.shared.acknowledge(receipt)"):
            self.assertIn(part, body)
        self.assertLess(body.index("jobs.finish(id)"),body.index("DownloadInbox.shared.acknowledge(receipt)"))
        self.assertIn("request.includesPendingChanges=false",source("Feather/Backend/Library/LibraryPayload.swift"))

if __name__ == "__main__": unittest.main()
