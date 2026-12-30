// Local OTA never fetches an identity, changes trust settings, consults
// legacy downloaded credentials, or falls back to a cleartext listener.
import Foundation
import Darwin
import Security
import NIOSSL

enum OTAIdentity {
	private static let lock = NSRecursiveLock()

	static func synchronized<T>(_ operation: () throws -> T) rethrows -> T {
		lock.lock(); defer { lock.unlock() }
		return try operation()
	}

	static func directory() throws -> URL {
		try PrivateMaterialStore.prepare()
		return PrivateMaterialStore.root.appendingPathComponent("OTAIdentity", isDirectory: true)
	}

	static func validate(directory: URL) throws {
		_ = try configuration(in: directory)
	}

	static func configuration(in folder: URL) throws -> TLSConfiguration {
		do {
			func read(_ name: String) throws -> [UInt8] {
				let fd = folder.appendingPathComponent(name).withUnsafeFileSystemRepresentation { path in
					path.map { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
				}
				guard fd >= 0 else { throw OTATransportError.identity }
				let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
				var info = stat()
				let limit = 256 * 1024
				guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
				      info.st_size > 0, info.st_size <= limit,
				      let data = try h.read(upToCount: limit + 1), data.count == Int(info.st_size)
				else { throw OTATransportError.identity }
				return Array(data)
			}

			let (chainBytes, keyBytes) = try synchronized {
				var info = stat()
				guard lstat(folder.path, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
					throw OTATransportError.identity
				}
				return try (read("chain.pem"), read("private-key.pem"))
			}
			let certs = try NIOSSLCertificate.fromPEMBytes(chainBytes)
			guard (1...16).contains(certs.count) else { throw OTATransportError.identity }
			let chain = try certs.map { cert -> SecCertificate in
				let der = Data(try cert.toDERBytes()) as CFData
				guard let certificate = SecCertificateCreateWithData(nil, der) else { throw OTATransportError.identity }
				return certificate
			}
			let policy = SecPolicyCreateSSL(true, "localhost" as CFString)
			var result: SecTrust?
			guard SecTrustCreateWithCertificates(chain as CFArray, policy, &result) == errSecSuccess,
			      let trust = result, SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
			      SecTrustEvaluateWithError(trust, nil) else { throw OTATransportError.identity }

			// No interactive stdin prompts or cached passphrases in a mobile server.
			let noPrompt: NIOSSLPassphraseCallback<[UInt8]> = { _ in throw OTATransportError.identity }
			let key = try NIOSSLPrivateKey(bytes: keyBytes, format: .pem, passphraseCallback: noPrompt)
			let tls = TLSConfiguration.makeServerConfiguration(
				certificateChain: certs.map { .certificate($0) }, privateKey: .privateKey(key)
			)
			// Validate configuration before exposing the manifest URL.
			_ = try NIOSSLContext(configuration: tls)
			return tls
		} catch {
			throw OTATransportError.identity
		}
	}
}
