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
        runImport(ipa, download: download, sourceProvenance: sourceProvenance) { result in
            switch result { case .success: completion(nil); case .failure(let error): completion(error) }
        }
    }

    static func importForSigning(_ url: URL, download: Download? = nil,
                                 stored: @escaping @MainActor (RouteGeneration) -> Void, completion: @escaping (Result<String, Error>) -> Void) {
        runImport(url, download: download, sourceProvenance: nil, stored:stored, completion: completion)
    }

    private static func runImport(
        _ ipa: URL, download: Download?, sourceProvenance: SourceAppProvenance?,
        stored: (@MainActor (RouteGeneration) -> Void)? = nil, completion: @escaping (Result<String, Error>) -> Void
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
            await jobs.noteInput(id, archive: ipa)
            var failure: Error?, ownsSlot = false
            var returnedID = handler.libraryID
            var reservation: ArchiveImportReservation?
            var readingGate: ByteSampleGate?
            do {
                try await jobs.acquire(id, resource: .io, inputBytes: JobInputSize.file(ipa)); ownsSlot = true
                try await jobs.checkRunning(id)
                await jobs.progress(id, stage: "Reading")
                let reading = await jobs.byteGate(id, stage: .reading)
                readingGate = reading
                let decision = try await ArchiveImportIndex.shared.resolve(source: ipa, hashProgress: { reading.offer($0, $1) },
                                                                         isCancelled: { signal.isCancelled }, validate: { receipt in
                    await reading.finish()
                    guard await MainActor.run(body: { (try? LibraryPayload.exists("Imported", receipt.versionID, storage: .shared)) == true }),
                          LibraryPayload.hasProjection(receipt.versionID),
                          BundleSnapshots.shared.hasVersion(receipt.versionID) else { return false }
                    // A receipt is an optimization hint. Reuse only after the private
                    // manifest and every referenced object validate against the current bytes.
                    let verified = try await jobs.measuringBytes(id, stage: .verifyingLibrary) { samples in
                        try await BundleSnapshots.shared.validate(version: receipt.versionID, cancelled: { signal.isCancelled },
                                                                  progress: { samples.offer($0, $1) })
                    }
                    return verified == receipt.manifestSHA256
                }, extract: { pinned in
                    await reading.finish()
                    let direct = try await jobs.measuringBytes(id, stage: .streamingImport) { samples in
                        try await handler.captureDirect(pinned, cancelled: { signal.isCancelled },
                                                        progress: { samples.offer($0, $1) }, examiningProjection: {
                            await samples.finish()
                            await jobs.progress(id, stage: TaskPhase.checking.rawValue)
                        })
                    }
                    if direct { return }
                    try await jobs.checkRunning(id)
                    try await handler.copy()
                    try await jobs.measuringBytes(id, stage: .extracting) { samples in
                        try await handler.extract(source: pinned, progress: { samples.offer($0, $1) }, isCancelled: { signal.isCancelled })
                    }
                })
                switch decision {
                case .reused(let receipt):
                    try await jobs.checkRunning(id)
                    returnedID = receipt.versionID.uuidString
                    await stored?(RouteGeneration(version:receipt.versionID,manifest:receipt.manifestSHA256))
                case .extracted(let locked):
                    reservation = locked
                    try await jobs.checkRunning(id)
                    if !handler.preparedForPublication {
                        await jobs.progress(id, stage: TaskPhase.checking.rawValue)
                        try await jobs.measuringBytes(id, stage: .optimizing, announce: false) { samples in
                            try await handler.prepareForPublication(isCancelled: { signal.isCancelled }, progress: { samples.offer($0, $1) })
                        }
                    }
                    try await jobs.checkRunning(id)
                    await jobs.progress(id, stage: "Saving")
                    await jobs.setCancellation(id,handler:nil)
                    try await handler.addToDatabase()
                    if let proof = handler.directEvidence {
                        await jobs.noteArchiveReuse(id, inflated: proof.inflatedBytes, resumed: proof.resumedBytes,
                                                    members: proof.resumedMembers)
                    }
                    if let uuid=UUID(uuidString:handler.libraryID), let seal=handler.manifestSHA256 {
                        // The durable DB is already committed; an index error is a later
                        // cache miss, not a reason to delete the user's saved application.
                        try? locked.publish(versionID:uuid,manifestSHA256:seal)
                        await stored?(RouteGeneration(version:uuid,manifest:seal))
                    }
                }
            } catch { failure = error }
            await readingGate?.finish()
            reservation?.close()
            try? await handler.clean()
            if ownsSlot { await jobs.release(id) }
            let finalID = returnedID, outcome = failure
            await MainActor.run {
                if let outcome {
                    completion(.failure(jobs.stopWithError(id, outcome)))
                } else { jobs.finish(id); completion(.success(finalID)) }
            }
        }
    }

    static func signPackageFile(
        _ app: AppInfoPresentable, using options: Options, icon: UIImage?, certificate: CertificatePair?,
        jobID: UUID = UUID(), publicationID: UUID = UUID(), inputGeneration: RouteGeneration? = nil,
        sealed: (@MainActor (RouteGeneration) -> Void)? = nil,
        review: @escaping @MainActor (SignatureReview, @escaping @Sendable () -> Bool) async -> Bool,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        Task { @MainActor in
            let jobs = JobCenter.shared
            let cancel = TransferCancellation()
            let id = jobs.start(.sign, title: "Sign", stage: "Preparing", id: jobID) { cancel.cancel() }
            jobs.noteInput(id, bundleID: app.identifier)
            // Older settings are normally migrated by standardProvisioning.
            // An explicitly supplied legacy attachment must fail before
            // resolving signing files, staging a bundle or opening an archive.
            if options.injectionFiles.contains(where: { $0.pathExtension.lowercased() == "deb" }) {
                completion(.failure(jobs.stopWithError(id,JobIssue(reason:.legacySigningArchive)))); return
            }
            guard let identity = certificate,
                  let rawID = app.uuid, let sourceID = UUID(uuidString:rawID),
                  options.signingOption == .default,
                  !options.ppqProtection, !options.dynamicProtection,
                  options.injectionFiles.isEmpty, options.disInjectionFiles.isEmpty,
                  !options.experiment_replaceSubstrateWithEllekit, !options.experiment_supportLiquidGlass,
                  !options.removeProvisioning, options.appEntitlementsFile == nil, !options.mergeEntitlements,
                  options.removeFiles.isEmpty else {
                completion(.failure(jobs.stopWithError(id, SigningFileHandlerError.standardSigningRequired))); return
            }
            if let expected=inputGeneration, !expected.valid || expected.version != sourceID {
                completion(.failure(jobs.stopWithError(id, JobIssue(reason:.sourceChanged)))); return
            }
            let storedFlag = identity.revoked, storedExpired = identity.expiration.map { $0 <= Date() } ?? false
            let selectedProfile=Storage.shared.getFile(.provision,from:identity),selectedKey=Storage.shared.getFile(.certificate,from:identity)
            guard let profile=selectedProfile,let key=selectedKey else {
                // Nothing can be staged or signed without both materials. Still deliver
                // the actual evidence and recovery options instead of a generic options error.
                let credential=Storage.shared.reviewCredential(identity)
                Task {
                    let report=await Task.detached(priority:.utility) {
                        PublicSigningInputs.inspect(selectedProfile,key:selectedKey,credential:credential)
                            .preliminary(savedFlag:storedFlag,storedExpired:storedExpired)
                    }.value
                    _ = await review(report,{cancel.isCancelled})
                    completion(.failure(jobs.stopWithError(id,SigningFileHandlerError.standardSigningRequired)))
                }
                return
            }
            let selectedID = identity.uuid
            let validateRecord: @MainActor () throws -> Void = {
                guard let selectedID, identity.uuid == selectedID, !identity.isDeleted,
                      identity.managedObjectContext === Storage.shared.context, !identity.revoked,
                      identity.expiration.map({ $0 > Date() }) ?? true,
                      Storage.shared.getFile(.provision,from:identity) == profile,
                      Storage.shared.getFile(.certificate,from:identity) == key
                else { throw JobIssue(reason:.signingReviewChanged) }
                try Storage.shared.checkSigningCertificate(identity, id: selectedID)
            }
            let livePassword: @MainActor () throws -> String = {
                try validateRecord()
                // An absent item is not a fresh authorization for an empty password.
                // Legitimate empty passwords are stored as present zero-length data.
                guard let selectedID, let raw = try? CertificateSecret.read(selectedID),
                      let current = String(data:raw,encoding:.utf8) else { throw JobIssue(reason:.signingReviewChanged) }
                return current
            }
            let legacy = LibraryPayload.legacyRoot(id:sourceID,signed:app.isSigned)
            let handler = SigningHandler(app: app, options: options, publicationID: publicationID)
            handler.appIcon = icon; handler.appCertificate = identity
            let initialCredential: @MainActor () -> ReviewCredential = { Storage.shared.reviewCredential(identity) }
            Task.detached(priority: .utility) {
                var failure: Error?
                do {
                    try await SigningJobPhases.run(acquire:{ lane in
                        try await jobs.acquire(id,resource:lane == .prepare ? .io : .sign)
                    },release:{ await jobs.release(id) },prepare:{ () async throws -> PreparedSignatureReview in
                        try await jobs.checkRunning(id)
                        let inputs=PublicSigningInputs.inspect(profile,key:key,credential:await initialCredential())
                        let preliminary=inputs.preliminary(savedFlag:storedFlag,storedExpired:storedExpired)
                        let binding=ReviewedSigningMaterial(inputs)
                        if !preliminary.permitsConfirmation || binding == nil {
                            return PreparedSignatureReview(report:preliminary,binding:nil)
                        }
                        try await jobs.measuringBytes(id, stage: .copying) { samples in
                            try await handler.makeWritableCopy(id:sourceID,legacy:legacy,expected:inputGeneration,cancelled:{ cancel.isCancelled },
                                                               progress:{ samples.offer($0,$1) })
                        }
                        try await jobs.checkRunning(id)
                        await jobs.progress(id, stage:"Checking signature")
                        let report=try await handler.prepareReview(inputs:inputs,cancelled:{ cancel.isCancelled })
                        return PreparedSignatureReview(report:report,binding:binding)
                    },consent:{ prepared in
                        try await jobs.checkRunning(id)
                        await jobs.progress(id,stage:"Waiting for confirmation")
                        let accepted=await review(prepared.report,{ cancel.isCancelled })
                        try await jobs.checkRunning(id)
                        guard accepted else { throw CancellationError() }
                        guard prepared.ready else { throw SigningFileHandlerError.standardSigningRequired }
                    },sign:{ prepared in
                        guard let binding=prepared.binding else { throw JobIssue(reason:.signingReviewChanged) }
                        try await jobs.checkRunning(id)
                        let currentPassword=try await livePassword()
                        // Expiry can cross the review/queue boundary. The native bridge also compares
                        // the actual loaded certificate + entire CMS bytes immediately before signing.
                        func checkCurrent(_ password:String) throws {
                            let current=PublicSigningInputs.inspect(profile,key:key,password:password)
                            guard ReviewedSigningMaterial(current) == binding, current.summary().permitsConfirmation
                            else { throw JobIssue(reason:.signingReviewChanged) }
                        }
                        try checkCurrent(currentPassword)
                        await jobs.progress(id,stage:"Signing")
                        try await handler.signReviewed(profile:profile,key:key,password:currentPassword,binding:binding,
                                                       cancelled:{ cancel.isCancelled }) { finished,read,total in
                            if finished { await jobs.progress(id,stage:TaskPhase.finishingSignature.rawValue) }
                            else { await jobs.progress(id,stage:TaskPhase.readingMainResources.rawValue,current:read,total:total,unit:.bytes) }
                        }
                        try await jobs.checkRunning(id)
                        let manifest = try await jobs.measuringBytes(id,stage:.optimizing) { samples in
                            try await handler.publishSnapshot(isCancelled:{ cancel.isCancelled },progress:{ samples.offer($0,$1) })
                        }
                        await sealed?(RouteGeneration(version:publicationID,manifest:manifest))
                        try await jobs.checkRunning(id)
                        try checkCurrent(try await livePassword())
                        await jobs.progress(id,stage:"Saving")
                        await jobs.setCancellation(id,handler:nil)
                        try await handler.addToDatabase {
                            try jobs.checkRunning(id)
                            guard !cancel.isCancelled else { throw CancellationError() }
                            try validateRecord()
                        }
                    })
                } catch { failure = error }
                try? await handler.clean()
                await MainActor.run {
                    if let failure {
                        completion(.failure(jobs.stopWithError(id, failure)))
                    } else { jobs.finish(id); completion(.success(handler.libraryID)) }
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
	
	static func movePairing(_ url: URL, completion: @escaping (Bool) -> Void) {
		Task.detached(priority: .utility) {
			do {
				try PrivateMaterialStore.importPairing(url)
				await MainActor.run { HeartbeatManager.shared.start(true); completion(true) }
			} catch { await MainActor.run { completion(false) } }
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
					UIAlertController.showAlertWithOk(title: .localized("Error"), message: JobIssue.safe(error).reason.summary)
				}
			}
		}
	}
	
    static func exportCertificateAndOpenUrl(using template: String) {
        // Custom URLs can be invoked by other apps. Never send a PKCS#12 key or
        // its password to a caller-selected URL (including an encoded callback).
        UIAlertController.showAlertWithOk(title: .localized("Certificate"), message: issueText("Certificate export through external URLs is not supported."))
    }
}
