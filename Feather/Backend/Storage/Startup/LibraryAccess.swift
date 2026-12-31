import Foundation
import Combine
import UIKit

/// The gate owns no Core Data rows. All callers use the same container on every attempt.
@MainActor final class LibraryAccess: ObservableObject {
	static let shared = LibraryAccess()
	static let openAttemptEnded = Notification.Name("Feather.library.openAttemptEnded")
	static let becameReady = Notification.Name("Feather.library.becameReady")
	@Published private(set) var gate = LibraryOpenGate()
	private let loader: SameLibraryStore
	private init() {
		let fm = FileManager.default
		let docs = fm.urls(for:.documentDirectory,in:.userDomainMask)[0]
		let support = fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
		loader = SameLibraryStore(container:Storage.shared.container, legacyRoots:[
			docs.appendingPathComponent("Unsigned"), docs.appendingPathComponent("Signed"),
			docs.appendingPathComponent("Certificates"), support.appendingPathComponent("FeatherBundleSnapshots-v1"),
			support.appendingPathComponent("FeatherLibraryViews-v1"),support.appendingPathComponent("FeatherPrivate/Certificates")
		])
	}
	var ready: Bool { gate.ready }

	func request(_ trigger: LibraryOpenGate.Trigger) {
		let app = UIApplication.shared
		guard let attempt = gate.request(trigger,protected:app.isProtectedDataAvailable) else { return }
		loader.open { [weak self] result in
			Task { @MainActor in
				guard let self, self.gate.phase == .opening(attempt) else { return }
				self.gate.finish(attempt,result:result,protected:UIApplication.shared.isProtectedDataAvailable)
				if self.ready { NotificationCenter.default.post(name:Self.becameReady,object:self) }
				NotificationCenter.default.post(name: Self.openAttemptEnded, object: self)
			}
		}
	}
}
