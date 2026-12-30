//
//  Storage+Certificate.swift
//  Feather
//
//  Created by samara on 16.04.2025.
//

import CoreData
import UIKit
import NimbleExtensions
import Zsign

// MARK: - Class extension: certificate
extension Storage {
	func addCertificate(
		uuid: String,
		password: String? = nil,
		nickname: String? = nil,
		ppq: Bool = false,
		expiration: Date,
		isDefault: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		let generator = UIImpactFeedbackGenerator(style: .light)
		
		do { try CertificateSecret.insert(Data((password ?? "").utf8), for: uuid) }
		catch { completion(error); return }
		let new = CertificatePair(context: context)
		new.uuid = uuid
		new.date = Date()
		new.password = nil
		new.ppQCheck = ppq
		new.expiration = expiration
		new.nickname = nickname
		new.isDefault = isDefault
		do { try context.save() }
		catch { context.delete(new); try? CertificateSecret.remove(uuid); completion(error); return }
		// Offline import; a separate explicit user action can request a revocation check.
		generator.impactOccurred()
		completion(nil)
	}
	
	func deleteCertificate(for cert: CertificatePair) {
		guard let id = cert.uuid else { return }
		do {
			_ = try certificatePassword(cert) // Do not partially delete while the keychain is locked.
			try PrivateMaterialStore.deleteCertificates(id)
			try CertificateSecret.remove(id)
		} catch { Self.showCredentialAccessError(); return }
		context.delete(cert)
		saveContext()
	}
	
	func getCertificate(for index: Int) -> CertificatePair? {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]

		guard
			let results = try? context.fetch(fetchRequest),
			index >= 0 && index < results.count
		else {
			return nil
		}
		
		return results[index]
	}
	
	func revokagedCertificate(for cert: CertificatePair) {
		guard !cert.revoked, let password = try? certificatePassword(cert),
			let profile = getFile(.provision, from: cert), let key = getFile(.certificate, from: cert) else { return }
		
		Zsign.checkRevokage(
			provisionPath: profile.path,
			p12Path: key.path,
			p12Password: password
		) { (status, _, _) in
			if status == 1 {
				DispatchQueue.main.async {
					cert.revoked = true
					self.saveContext()
				}
			}
		}
	}
	
	enum FileRequest: String {
		case certificate = "p12"
		case provision = "mobileprovision"
	}
	
	func getFile(_ type: FileRequest, from cert: CertificatePair) -> URL? {
		guard let url = getUuidDirectory(for: cert) else {
			return nil
		}
		
		let matches = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
			options: [.skipsHiddenFiles]))?.filter { $0.pathExtension.lowercased() == type.rawValue }
		return matches?.count == 1 ? matches?.first : nil
	}
	
	func getProvisionFileDecoded(for cert: CertificatePair) -> Certificate? {
		guard let url = getFile(.provision, from: cert) else {
			return nil
		}
		
		let read = CertificateReader(url)
		return read.decoded
	}
	
	func getUuidDirectory(for cert: CertificatePair) -> URL? {
		guard let uuid = cert.uuid else {
			return nil
		}
		
		return try? PrivateMaterialStore.certificateDirectory(uuid)
	}
	
	func getAllCertificates() -> [CertificatePair] {
		let fetchRequest: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]
		return (try? context.fetch(fetchRequest)) ?? []
	}
}

extension Storage {
	// Context-queue only. The optional legacy field stays in the model for existing stores.
	func certificatePassword(_ cert: CertificatePair) throws -> String {
		guard let id = cert.uuid, let ctx = cert.managedObjectContext, !cert.isDeleted else { throw CredentialError.invalid }
		let legacy = cert.password
		return try SecretMigration.resolve(legacy: legacy, read: { try CertificateSecret.read(id) },
			insert: { try CertificateSecret.insert($0, for: id) }, retire: {
				cert.password = nil
				do { try ctx.save() } catch { cert.password = legacy; throw error }
			})
	}

	func migrateCertificatePasswords() {
		// Use the same context queue as explicit deletion/import; never resurrect a deleted secret
		// using a stale background-context object. Only small per-identity items are handled here.
		context.perform {
			let request: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
			request.predicate = NSPredicate(format: "password != nil")
			request.fetchBatchSize = 16
			do {
				var issue = false
				for cert in try self.context.fetch(request) {
					do { _ = try self.certificatePassword(cert) } catch { issue = true }
				}
				UserDefaults.standard.set(issue, forKey: "Feather.secretMigrationNeedsReview")
			} catch { UserDefaults.standard.set(true, forKey: "Feather.secretMigrationNeedsReview") }
		}
	}
	static func showCredentialAccessError() {
		DispatchQueue.main.async {
			UIAlertController.showAlertWithOk(title: .localized("Certificates"),
				message: .localized("Unlock this device and resolve any conflicting legacy credentials before retrying. No legacy credential was overwritten."))
		}
	}
}
