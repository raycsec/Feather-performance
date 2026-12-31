//
//  CertificateReader.swift
//  Feather
//
//  Created by samara on 16.04.2025.
//

import Foundation

class CertificateReader: NSObject {
	let file: URL?
	var decoded: Certificate?
	
	init(_ file: URL?) {
		self.file = file
		super.init()
		self.decoded = self._readAndDecode()
	}
	
	private func _readAndDecode() -> Certificate? {
		guard let file = file else { return nil }
		
		guard let payload = PublicSigningInputs.profilePayload(file) else { return nil }
		return try? PropertyListDecoder().decode(Certificate.self, from: payload)
	}
}

extension CertificateReader {
    /// One read-only admission used by the real import before it can write a
    /// certificate row, and by the same-SHA interoperability controls. It does
    /// not sign or create a Keychain item.
    static func validatedImport(at privateDirectory:URL,password:String)throws->Certificate {
        let profile=privateDirectory.appendingPathComponent("profile.mobileprovision")
        let identity=privateDirectory.appendingPathComponent("identity.p12")
        try PublicSigningInputs.validateImport(profile,key:identity,password:password)
        guard let decoded=CertificateReader(profile).decoded else {throw SigningIdentityProblem.profileUnreadable}
        return decoded
    }
}
