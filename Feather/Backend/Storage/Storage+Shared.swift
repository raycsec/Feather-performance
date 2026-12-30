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
	
    func deleteApp(for app: AppInfoPresentable) {
        guard let object=app as? NSManagedObject, let raw=app.uuid, let id=UUID(uuidString:raw) else { return }
        let snap=LibraryPayload.hasProjection(id) || BundleSnapshots.shared.hasVersion(id)
        let old=LibraryPayload.legacyRoot(id:id,signed:app.isSigned)
        do {
            if snap { try LibraryPayload.writeMarker("deleting",id:id) }
            context.delete(object); try context.save()
        } catch { context.rollback(); return }
        deleteSourceMetadata(for: raw)
        Task.detached(priority:.utility) {
            if snap { try? await LibraryPayload.abort(id) }
            else { try? FileManager.default.removeFileIfNeeded(at:old) }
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
