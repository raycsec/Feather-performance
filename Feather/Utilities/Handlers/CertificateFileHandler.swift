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
		let folder = try PrivateMaterialStore.saveCertificate(_uuid, key: _key, profile: _provision)
		let profile = folder.appendingPathComponent("profile.mobileprovision")
		guard FR.checkPasswordForCertificate(for: folder.appendingPathComponent("identity.p12"),
			with: _keyPassword ?? "", using: profile), let decoded = CertificateReader(profile).decoded else {
            // Classify only the already-rejected attempt; diagnostic inspection
            // never admits a credential rejected by the normal import path.
            let problem=PublicSigningInputs.inspect(profile,key:folder.appendingPathComponent("identity.p12"),
                credential:.available(_keyPassword ?? "")).identityProblem
			try? _fileManager.removeItem(at: folder)
            if let problem { throw problem }
			throw CertificateFileHandlerError.certNotValid
		}
		preparedFolder = folder; _certPair = decoded
	}

	@MainActor func addToDatabase() async throws {
		do {
			try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
				Storage.shared.addCertificate(uuid: _uuid, password: _keyPassword, nickname: _certNickname,
					ppq: _certPair?.PPQCheck ?? false, expiration: _certPair?.ExpirationDate ?? Date(),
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

private enum CertificateFileHandlerError: Error {
	case certNotValid
}
