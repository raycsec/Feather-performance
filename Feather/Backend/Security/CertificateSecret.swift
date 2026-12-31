import Foundation
#if canImport(Security)
import Security
#endif

enum CredentialError: Error { case unavailable, conflict, invalid, missing, alreadyExists, keychain(Int32) }

/// Retire legacy state only after rereading and comparing the destination. Never overwrite on conflict.
enum SecretMigration {
	static func resolve(legacy: String?, read: () throws -> Data?, insert: (Data) throws -> Void, retire: () throws -> Void) throws -> String {
		let saved = try read()
		guard let legacy else {
			guard let saved else { throw CredentialError.missing }
			guard let result = String(data: saved, encoding: .utf8) else { throw CredentialError.invalid }
			return result
		}
		let bytes = Data(legacy.utf8)
		if let saved, saved != bytes { throw CredentialError.conflict }
		if saved == nil { try insert(bytes) }
		guard try read() == bytes else { throw CredentialError.unavailable }
		try retire()
		return legacy
	}
}

#if canImport(Security)
enum CertificateSecret {
	private static func query(_ id: String) throws -> [String:Any] {
		guard UUID(uuidString: id)?.uuidString.lowercased() == id.lowercased() else { throw CredentialError.invalid }
		return [kSecClass as String:kSecClassGenericPassword, kSecAttrAccount as String:id,
			kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Feather") + ".private-pkcs12.v1",
			kSecAttrSynchronizable as String:false]
	}
	static func read(_ id: String) throws -> Data? {
		var q = try query(id); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
		var result: CFTypeRef?
		let code = SecItemCopyMatching(q as CFDictionary, &result)
		if code == errSecItemNotFound { return nil }
		guard code == errSecSuccess else { throw CredentialError.keychain(code) }
		guard let bytes = result as? Data else { throw CredentialError.invalid }
		return bytes
	}
	static func insert(_ bytes: Data, for id: String) throws {
		var q = try query(id); q[kSecValueData as String] = bytes
		q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
		let code = SecItemAdd(q as CFDictionary,nil)
		guard code == errSecSuccess || code == errSecDuplicateItem else { throw CredentialError.keychain(code) }
		guard try read(id) == bytes else { throw CredentialError.conflict }
	}
    /// No password bytes are returned just to determine whether a missing-item
    /// repair is appropriate. SecItemAdd below remains the atomic arbiter.
    static func isAbsent(_ id:String)throws->Bool {
        var q=try query(id); q[kSecMatchLimit as String]=kSecMatchLimitOne
        q[kSecReturnAttributes as String]=true // Never request the existing value for an absence check.
        var attributes:CFTypeRef?
        let code=SecItemCopyMatching(q as CFDictionary,&attributes)
        if code==errSecItemNotFound { return true }
        guard code==errSecSuccess else { throw CredentialError.keychain(code) }
        return false
    }
    static func insertOnlyIfAbsent(_ bytes:Data,for id:String)throws {
        var q=try query(id);q[kSecValueData as String]=bytes
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let code=SecItemAdd(q as CFDictionary,nil)
        if code==errSecDuplicateItem { throw CredentialError.alreadyExists }
        guard code==errSecSuccess else { throw CredentialError.keychain(code) }
        // If the device locks between add and observation, return unknown. Never
        // overwrite or "undo" anything that might belong to a later transaction.
        guard try read(id)==bytes else { throw CredentialError.unavailable }
    }
	static func remove(_ id: String) throws {
		let q = try query(id)
		let code = SecItemDelete(q as CFDictionary)
		guard code == errSecSuccess || code == errSecItemNotFound else { throw CredentialError.keychain(code) }
	}
}
#endif
