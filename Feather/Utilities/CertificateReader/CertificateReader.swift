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
		
		guard let bytes=PublicSigningInputs.boundedFile(file,max:16<<20),
              case let .success(profile)=PublicSigningInputs.profileDictionary(bytes) else {return nil}
        return try? Certificate(profile:profile)
	}
}

extension CertificateReader {
    /// One read-only admission used by the real import before it can write a
    /// certificate row, and by the same-SHA interoperability controls. It does
    /// not sign or create a Keychain item.
    static func validatedImport(at privateDirectory:URL,password:String)throws->Certificate {
        let profile=privateDirectory.appendingPathComponent("profile.mobileprovision")
        let identity=privateDirectory.appendingPathComponent("identity.p12")
        // Reuse the very same snapshot that supplied the checked member and envelope
        // digest. No race or second stricter decoder between admission and registration.
        return try Certificate(profile:PublicSigningInputs.validateImport(profile,key:identity,password:password,privateRegistration:true))
    }
}
