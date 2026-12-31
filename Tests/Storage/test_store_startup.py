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

if __name__ == "__main__": unittest.main()
