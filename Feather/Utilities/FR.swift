//
//  FR.swift
//  Feather
//
//  Created by samara on 22.04.2025.
//

import Foundation.NSURL
import UIKit.UIImage
import ZsignC
import NimbleJSON
import AltSourceKit
import IDeviceSwift

enum FR {
    static func handlePackageFile(
        _ ipa: URL, download: Download? = nil, sourceProvenance: SourceAppProvenance? = nil,
        completion: @escaping (Error?) -> Void
    ) {
        Task.detached(priority: .utility) {
            let jobs = await JobCenter.shared
            let signal = TransferCancellation()
            let id = download?.jobID ?? UUID()
            let handler = AppFileHandler(file: ipa, download: download, sourceProvenance: sourceProvenance)
            if let download, !download.onlyArchiving {
                await jobs.requestProcessingTime(id)
                await jobs.setCancellation(id) { signal.cancel() }
            } else {
                await jobs.start(.importApp, title: "Import", stage: "Preparing", id: id) { signal.cancel() }
            }
            var failure: Error?
            do {
                try await jobs.acquire(id, resource: .io)
                try await jobs.checkRunning(id)
                await jobs.progress(id, stage: "Reading")
                try await handler.copy()
                await jobs.progress(id, stage: "Extracting")
                try await handler.extract(progress: { done, total in
                    Task { @MainActor in jobs.progress(id, stage: "Extracting", current: done, total: total, unit: .bytes) }
                }, isCancelled: { signal.isCancelled })
                try await jobs.checkRunning(id)
                await jobs.progress(id, stage: "Checking signature")
                try await handler.prepareForPublication(isCancelled: { signal.isCancelled }, progress: { done, total in
                    Task { @MainActor in jobs.progress(id, stage: "Optimizing storage", current: done, total: total, unit: .items) }
                })
                try await jobs.checkRunning(id)
                await jobs.progress(id, stage: "Saving")
                // Publication is a short transaction. Do not offer cancellation between move and DB save.
                await jobs.setCancellation(id, handler: nil)
                try await handler.move()
                try await handler.addToDatabase()
            } catch { failure = error }
            try? await handler.clean()
            await jobs.release(id)
            await MainActor.run {
                if let failure { jobs.stopWithError(id, failure, description: "Import failed. Check available space and the source package.") }
                else { jobs.finish(id) }
                completion(failure)
            }
        }
    }

    static func signPackageFile(
        _ app: AppInfoPresentable, using options: Options, icon: UIImage?, certificate: CertificatePair?,
        completion: @escaping (Error?) -> Void
    ) {
        Task { @MainActor in
            let jobs = JobCenter.shared
            let cancel = TransferCancellation()
            let id = jobs.start(.sign, title: "Sign", stage: "Preparing") { cancel.cancel() }
            guard let identity = certificate, identity.revoked != true, identity.expiration.map({ $0 > Date() }) ?? true,
                  let original = Storage.shared.getAppDirectory(for: app),
                  let profile = Storage.shared.getFile(.provision, from: identity),
                  let key = Storage.shared.getFile(.certificate, from: identity), options.signingOption == .default,
                  !options.ppqProtection, !options.dynamicProtection,
                  options.injectionFiles.isEmpty, options.disInjectionFiles.isEmpty,
                  !options.experiment_replaceSubstrateWithEllekit, !options.experiment_supportLiquidGlass,
                  !options.removeProvisioning, options.appEntitlementsFile == nil, !options.mergeEntitlements,
                  options.removeFiles.isEmpty else {
                jobs.fail(id, message: "A valid signing identity and standard provisioning are required.")
                completion(SigningFileHandlerError.standardSigningRequired); return
            }
            let handler = SigningHandler(app: app, options: options)
            handler.appIcon = icon; handler.appCertificate = identity
            let password = identity.password ?? ""
            Task.detached(priority: .utility) {
                var failure: Error?
                do {
                    try await jobs.acquire(id, resource: .sign)
                    try await jobs.checkRunning(id)
                    await jobs.progress(id, stage: "Preparing signing copy")
                    try await handler.copy(from: original)
                    try await jobs.checkRunning(id)
                    await jobs.progress(id, stage: "Signing")
                    try await handler.signAuthorized(profile: profile, key: key, password: password)
                    try await jobs.checkRunning(id)
                    await jobs.progress(id, stage: "Optimizing storage")
                    try await handler.optimize(matching: original, isCancelled: { cancel.isCancelled }, progress: { done, total in
                        Task { @MainActor in jobs.progress(id, stage: "Optimizing storage", current: done, total: total, unit: .items) }
                    })
                    try await jobs.checkRunning(id)
                    await jobs.progress(id, stage: "Saving")
                    await jobs.setCancellation(id, handler: nil)
                    try await handler.move()
                    try await handler.addToDatabase()
                } catch { failure = error }
                try? await handler.clean(); await jobs.release(id)
                await MainActor.run {
                    if let failure { jobs.stopWithError(id, failure, description: "Signing failed. No new signed entry was published.") }
                    else { jobs.finish(id) }
                    completion(failure)
                }
            }
        }
    }

	static func handleCertificateFiles(
		p12URL: URL,
		provisionURL: URL,
		p12Password: String,
		certificateName: String = "",
		isDefault: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		Task.detached {
			let handler = CertificateFileHandler(
				key: p12URL,
				provision: provisionURL,
				password: p12Password,
				nickname: certificateName.isEmpty ? nil : certificateName,
				isDefault: isDefault
			)
			
			do {
				try await handler.copy()
				try await handler.addToDatabase()
				await MainActor.run {
					completion(nil)
				}
			} catch {
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	static func checkPasswordForCertificate(
		for key: URL,
		with password: String,
		using provision: URL
	) -> Bool {
		defer {
			password_check_fix_free(provision.path)
		}
		
		password_check_fix(provision.path)
		
		if (!p12_password_check(key.path, password)) {
			return false
		}
		
		return true
	}
	
	static func movePairing(_ url: URL) {
		let fileManager = FileManager.default
		let dest = URL.documentsDirectory.appendingPathComponent("pairingFile.plist")
		
		try? fileManager.removeFileIfNeeded(at: dest)
		
		try? fileManager.copyItem(at: url, to: dest)
		
		HeartbeatManager.shared.start(true)
	}
	
	static func downloadSSLCertificates(
		from urlString: String,
		completion: @escaping (Bool) -> Void
	) {
		let generator = UINotificationFeedbackGenerator()
		generator.prepare()
		
		NBFetchService().fetch(from: urlString) { (result: Result<ServerView.ServerPackModel, Error>) in
			switch result {
			case .success(let pack):
				do {
					try FileManager.forceWrite(content: pack.key, to: "server.pem")
					try FileManager.forceWrite(content: pack.cert, to: "server.crt")
					try FileManager.forceWrite(content: pack.info.domains.commonName, to: "commonName.txt")
					generator.notificationOccurred(.success)
					completion(true)
				} catch {
					completion(false)
				}
			case .failure(_):
				completion(false)
			}
		}
	}
	
	static func handleSource(
		_ urlString: String,
		competion: @escaping () -> Void
	) {
		guard let url = URL(string: urlString) else { return }
		
		NBFetchService().fetch<ASRepository>(from: url) { (result: Result<ASRepository, Error>) in
			switch result {
			case .success(let data):
				let id = data.id ?? url.absoluteString
				
				if !Storage.shared.sourceExists(id) {
					Storage.shared.addSource(url, repository: data, id: id) { _ in
						competion()
					}
				} else {
					DispatchQueue.main.async {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Repository already added."))
					}
				}
			case .failure(let error):
				DispatchQueue.main.async {
					UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
				}
			}
		}
	}
	
	static func exportCertificateAndOpenUrl(using template: String) {
		// Helper that performs the export for a given certificate
		func performExport(for certificate: CertificatePair) {
			guard
				let certificateKeyFile = Storage.shared.getFile(.certificate, from: certificate),
				let certificateKeyFileData = try? Data(contentsOf: certificateKeyFile)
			else {
				return
			}
			
			let base64encodedCert = certificateKeyFileData.base64EncodedString()
			
			var allowedQueryParamAndKey = NSCharacterSet.urlQueryAllowed
			allowedQueryParamAndKey.remove(charactersIn: ";/?:@&=+$, ")
			
			guard let encodedCert = base64encodedCert.addingPercentEncoding(withAllowedCharacters: allowedQueryParamAndKey) else {
				return
			}
			
			let urlStr = template
				.replacingOccurrences(of: "$(BASE64_CERT)", with: encodedCert)
				.replacingOccurrences(of: "$(PASSWORD)", with: certificate.password ?? "")
			
			guard let callbackUrl = URL(string: urlStr) else {
				return
			}
			
			UIApplication.shared.open(callbackUrl)
		}
		
		let certificates = Storage.shared.getAllCertificates()
		guard !certificates.isEmpty else { return }
		
		DispatchQueue.main.async {
			var selectionActions: [UIAlertAction] = []
			
			for cert in certificates {
				var title: String
				let decoded = Storage.shared.getProvisionFileDecoded(for: cert)
				
				title = cert.nickname ?? decoded?.Name ?? .localized("Unknown")
				
				if let getTaskAllow = decoded?.Entitlements?["get-task-allow"]?.value as? Bool, getTaskAllow == true {
					title += " (" + .localized("Development") + ")"
				}
				
				let selectAction = UIAlertAction(title: title, style: .default) { _ in
					performExport(for: cert)
				}
				selectionActions.append(selectAction)
			}
			
			UIAlertController.showAlertWithCancel(
				title: .localized("Export Certificate"),
				message: .localized("Do you want to export your certificate to an external app? That app will be able to sign apps using your certificate."),
				style: .alert,
				actions: selectionActions
			)
		}
	}
}
