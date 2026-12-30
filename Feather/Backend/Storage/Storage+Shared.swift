//
//  Storage+Shared.swift
//  Feather
//
//  Created by samara on 17.04.2025.
//

import CoreData

// MARK: - Class extension: Apps (Shared)
extension Storage {
	func getUuidDirectory(for app: AppInfoPresentable) -> URL? {
        guard let raw=app.uuid, let id=UUID(uuidString:raw) else { return nil }
        return LibraryPayload.displayDirectory(id:id,legacy:LibraryPayload.legacyRoot(id:id,signed:app.isSigned))
	}
	
	func getAppDirectory(for app: AppInfoPresentable) -> URL? {
		guard let url = getUuidDirectory(for: app) else { return nil }
		return FileManager.default.getPath(in: url, for: "app")
	}
	
    /// Capture Core Data identities on the calling UI context, then commit an
    /// independent deletion transaction. Never roll back someone else's pending UI edits.
    func deleteApp(for app: AppInfoPresentable) { deleteVersions([app]) }

    func deleteVersions(_ apps: [AppInfoPresentable]) {
        struct Target {
            let id: UUID
            let row: NSManagedObjectID
            let legacy: URL
        }
        let targets = apps.compactMap { app -> Target? in
            guard let object = app as? NSManagedObject, !object.objectID.isTemporaryID,
                  let raw = app.uuid, let id = UUID(uuidString: raw) else { return nil }
            return Target(id: id, row: object.objectID, legacy: LibraryPayload.legacyRoot(id: id, signed: app.isSigned))
        }
        guard !targets.isEmpty else { return }
        let writer = container.newBackgroundContext()
        writer.perform {
            var committed = [(Target, Bool)]()
            do {
                for target in targets {
                    let row = try writer.existingObject(with: target.row)
                    let snapshot = LibraryPayload.hasProjection(target.id) || BundleSnapshots.shared.hasVersion(target.id)
                    if snapshot { try LibraryPayload.writeMarker("deleting", id: target.id) }
                    let metadata = NSFetchRequest<AppSourceMetadata>(entityName: "AppSourceMetadata")
                    metadata.predicate = NSPredicate(format: "appUUID == %@", target.id.uuidString)
                    for source in try writer.fetch(metadata) { writer.delete(source) }
                    writer.delete(row)
                    committed.append((target, snapshot))
                }
                try writer.save()
            } catch {
                writer.rollback() // only this private transaction
                return           // retain source files and markers on a failed/locked DB
            }
            Task.detached(priority: .utility) {
                for (target, snapshot) in committed {
                    if snapshot { try? await LibraryPayload.abort(target.id) }
                    else { try? FileManager.default.removeFileIfNeeded(at: target.legacy) }
                }
            }
        }
    }

	func getCertificate(from app: AppInfoPresentable) -> CertificatePair? {
		if let signed = app as? Signed {
			return signed.certificate
		}
		return nil
	}
}

// MARK: - Helpers
struct AnyApp: Identifiable {
	let base: AppInfoPresentable
	var archive: Bool = false
	
	var id: String {
		base.uuid ?? UUID().uuidString
	}
}

protocol AppInfoPresentable {
	var name: String? { get }
	var version: String? { get }
	var identifier: String? { get }
	var date: Date? { get }
	var icon: String? { get }
	var uuid: String? { get }
	var source: URL? { get }
	var isSigned: Bool { get }
	
}

extension Signed: AppInfoPresentable {
	var isSigned: Bool { true }
}

extension Imported: AppInfoPresentable {
	var isSigned: Bool { false }
}
