//
//  CertificateFileHandler.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import Foundation

final class CertificateFileHandler: NSObject {
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	
	private let _key: URL
	private let _provision: URL
	private let _keyPassword: String?
	private let _certNickname: String?
	private let _isDefault: Bool
	
	private var _certPair: Certificate?
	private var preparedFolder: URL?
	
	init(
		key: URL,
		provision: URL,
		password: String? = nil,
		nickname: String? = nil,
		isDefault: Bool = false
	) {
		self._key = key
		self._provision = provision
		self._keyPassword = password
		self._certNickname = nickname
		self._isDefault = isDefault

		super.init()
	}
	
	func copy() async throws {
		let folder:URL
        do { folder=try PrivateMaterialStore.saveCertificate(_uuid,key:_key,profile:_provision) }
        catch CertificateSourceReadError.identity { throw SigningIdentityProblem.fileUnavailable }
        catch CertificateSourceReadError.profile { throw SigningIdentityProblem.profileImportRead(.selected) }
        do {
            let decoded=try CertificateReader.validatedImport(at:folder,password:_keyPassword ?? "")
            preparedFolder=folder;_certPair=decoded
        } catch {
            // Only the new private UUID staging tree, never the caller's inputs or an older record.
            try? _fileManager.removeItem(at:folder)
            throw error
        }
	}

	@MainActor func addToDatabase() async throws {
		do {
            guard let current=_certPair else {throw SigningIdentityProblem.profileUnreadable}
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				Storage.shared.addCertificate(uuid: _uuid, password: _keyPassword, nickname: _certNickname,
					ppq: current.PPQCheck ?? false, expiration: current.ExpirationDate,
					isDefault: _isDefault) { error in
						if let error { continuation.resume(throwing: error) } else { continuation.resume() }
					}
			}
		} catch {
			if let preparedFolder { try? _fileManager.removeItem(at: preparedFolder) }
			throw error
		}
	}
}
