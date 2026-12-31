//
//  Storage+Certificate.swift
//  Feather
//
//  Created by samara on 16.04.2025.
//

import CoreData
import Security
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
		
		do {
			try CertificateRetirement.whileIdle {
				try CertificateRetirement.checkNewIdentity(uuid, in: container)
				try CertificateSecret.insert(Data((password ?? "").utf8), for: uuid)
				let new = CertificatePair(context: context)
				new.uuid = uuid; new.date = Date(); new.password = nil; new.ppQCheck = ppq
				new.expiration = expiration; new.nickname = nickname; new.isDefault = isDefault
				do { try context.save() }
				catch { context.delete(new); try? CertificateSecret.remove(uuid); throw error }
			}
		} catch { completion(error); return }
		// Offline import; a separate explicit user action can request a revocation check.
		generator.impactOccurred()
		completion(nil)
	}
	
	func deleteCertificate(for cert: CertificatePair) {
		retireCertificates(.one(cert.objectID))
	}

	static let cleanupIssueKey = "Feather.certificateCleanupNeedsReview"
	func retireCertificates(_ selection: CertificateRetirement.Selection?, quiet: Bool = false,
	                        afterCommit: ((Bool) -> Void)? = nil) {
		CertificateRetirement.schedule(selection, in: container, removeFiles: { try PrivateMaterialStore.deleteCertificates($0) },
		                               removeSecret: CertificateSecret.remove) { committed, error in
			if error == nil { UserDefaults.standard.set(false, forKey: Self.cleanupIssueKey) }
			else if committed || selection == nil { UserDefaults.standard.set(true, forKey: Self.cleanupIssueKey) }
			afterCommit?(committed)
			guard let error, !quiet else { return }
			let message = committed || selection == nil
				? issueText("Private certificate cleanup is pending. Unlock the device, check free space and retry.")
				: issueText("Certificate deletion was not saved. The original files and passwords were not removed.")
			let ns = error as NSError
			UIAlertController.showAlertWithOk(title: .localized("Certificates"),
			                                  message: message + " (\(ns.domain): \(ns.code))")
		}
	}

	func updateCertificate(_ cert: CertificatePair, _ edit: CertificateRetirement.Edit) {
		guard let id = cert.uuid else { return }
		CertificateRetirement.scheduleUpdate(edit, objectID: cert.objectID, id: id, in: container) { error in
			if let error {
				let ns = error as NSError
				UIAlertController.showAlertWithOk(title: .localized("Certificates"),
					message: issueText("The certificate could not be updated. Reopen Certificates and retry.") + " (\(ns.domain): \(ns.code))")
			}
		}
	}

	// Main-context callers publish a signed-version relationship inside this short
	// guard; deleting an identity concurrently must not resurrect a stale row.
	func withLiveCertificate<T>(_ cert: CertificatePair?, _ body: () throws -> T) throws -> T {
		guard let cert else { return try body() }
		return try CertificateRetirement.whileIdle {
			guard let id = cert.uuid, cert.managedObjectContext === context, !cert.isDeleted else { throw CredentialError.invalid }
			try CertificateRetirement.checkLiveRow(cert.objectID, id: id, in: container)
			return try body()
		}
	}

    /// Do not infer a locked phone from a failed PKCS#12 parser or any generic Keychain error.
    @MainActor func reviewCredential(_ cert:CertificatePair) -> ReviewCredential {
        guard UIApplication.shared.isProtectedDataAvailable else { return .unavailable(.protectedDataUnavailable) }
        do { return .available(try certificatePassword(cert)) }
        catch CredentialError.missing { return .unavailable(.secretMissing) }
        catch CredentialError.conflict { return .unavailable(.legacyConflict) }
        catch let CredentialError.keychain(code) {
            if code == errSecInteractionNotAllowed || code == errSecUserCanceled { return .unavailable(.keychainInteraction(code)) }
            if code == errSecAuthFailed || code == errSecMissingEntitlement {
                return .unavailable(.keychainDenied(code))
            }
            return .unavailable(.keychainUnavailable(code))
        } catch { return .unavailable(.savedCredentialUnreadable) }
    }

    @MainActor func checkSigningCertificate(_ cert: CertificatePair, id: String) throws {
        guard LibraryAccess.shared.ready else { throw JobIssue(reason: .signingReviewChanged) }
        do { try CertificateRetirement.checkSigningRow(cert.objectID, id: id, in: container) }
        catch { throw JobIssue(reason: .signingReviewChanged) }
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
					self.updateCertificate(cert, .revoked)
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
		func resolve() throws -> String {
			try SecretMigration.resolve(legacy: legacy, read: { try CertificateSecret.read(id) },
				insert: { try CertificateSecret.insert($0, for: id) }, retire: {
					cert.password = nil
					do { try ctx.save() } catch { cert.password = legacy; throw error }
				})
		}
		guard legacy != nil else { return try resolve() }
		return try CertificateRetirement.whileIdle {
			try CertificateRetirement.checkLiveRow(cert.objectID, id: id, in: container)
			return try resolve()
		}
	}

	func migrateCertificatePasswords() {
		// Retry only committed cleanup receipts after the store is ready or protected data unlocks.
		retireCertificates(nil, quiet: true) { _ in self.migrateLiveCertificatePasswords() }
	}

	private func migrateLiveCertificatePasswords() {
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
				message: issueText("Unlock this device and resolve any conflicting legacy credentials before retrying. No legacy credential was overwritten."))
		}
	}
}
