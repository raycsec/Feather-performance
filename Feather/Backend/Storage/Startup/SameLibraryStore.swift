import Foundation
import CoreData

/// The only startup loader. The container, original SQLite URL and model survive retries.
/// Owns one serial utility queue; all state transitions visible to UI are delivered by LibraryAccess.
final class SameLibraryStore: @unchecked Sendable {
	let container: NSPersistentContainer
	private let expected: URL?
	private let legacy: [URL]
	private let worker = DispatchQueue(label:"Feather.library.open", qos:.userInitiated)
	init(container: NSPersistentContainer, legacyRoots: [URL]) {
		self.container = container; self.legacy = legacyRoots
		self.expected = container.persistentStoreDescriptions.first?.url?.standardizedFileURL
	}

	func open(completion: @escaping @Sendable (Result<Void,LibraryOpenProblem>) -> Void) {
		worker.async { [self] in
			guard let expected, expected.isFileURL, container.persistentStoreDescriptions.count == 1,
				let description = container.persistentStoreDescriptions.first,
				description.url?.standardizedFileURL == expected, description.type == NSSQLiteStoreType,
				!description.isReadOnly else { completion(.failure(.init(.invalid))); return }

			let presence = LibraryStorePresence(sqlite:expected, legacyRoots:legacy)
			do {
				try presence.preflight()
				if let pinned = try presence.pinnedIdentity() {
					let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
						ofType:NSSQLiteStoreType, at:expected, options:[NSReadOnlyPersistentStoreOption: true])
					guard let raw = metadata[NSStoreUUIDKey] as? String, UUID(uuidString:raw) == pinned else {
						throw LibraryOpenProblem(.identity)
					}
				}
			} catch { completion(.failure(.classify(error))); return }
			let coordinator = container.persistentStoreCoordinator
			func verify() -> Result<Void,LibraryOpenProblem> {
				guard coordinator.persistentStores.count == 1, let store = coordinator.persistentStores.first,
					store.type == NSSQLiteStoreType, store.url?.standardizedFileURL == expected, !store.isReadOnly else {
					return .failure(.init(.invalid))
				}
				guard let raw = coordinator.metadata(for: store)[NSStoreUUIDKey] as? String,
					let identity = UUID(uuidString:raw) else { return .failure(.init(.invalid)) }
				do { try presence.requireExistingFile(); try presence.confirm(identity:identity); return .success(()) }
				catch { return .failure(.classify(error)) }
			}
			if !coordinator.persistentStores.isEmpty { completion(verify()); return }
			// Synchronous on our worker, never block the main thread. The default
			// model's migration settings are preserved. No second container or fallback.
			description.shouldAddStoreAsynchronously = false
			container.loadPersistentStores { loaded, error in
				if let error { completion(.failure(.classify(error))); return }
				guard loaded.url?.standardizedFileURL == expected else { completion(.failure(.init(.invalid))); return }
				completion(verify())
			}
		}
	}
}
