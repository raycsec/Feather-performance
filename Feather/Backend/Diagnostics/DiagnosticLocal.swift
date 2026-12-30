// Device-only diagnostics. No API here accepts raw error text, a source address,
// credentials, HTTP metadata or arbitrary filesystem paths. All shared exports
// omit the entire object unless the user explicitly selects the local-details option.
import Foundation

struct DiagnosticLocal: Codable, Equatable, Sendable {
	enum Domain: String, Codable { case cocoa = "NSCocoaErrorDomain", posix = "NSPOSIXErrorDomain", url = "NSURLErrorDomain", osStatus = "NSOSStatusErrorDomain", provider = "NSFileProviderErrorDomain", archive = "Feather.ArchiveIO", snapshot = "Feather.SnapshotIPA" }
	let domain: Domain?
	let code: Int?
	let archive: String?
	let bundleID: String?

	var isEmpty: Bool { domain == nil && archive == nil && bundleID == nil }

	init(archive url: URL? = nil, bundleID: String? = nil, error: Error? = nil) {
		let e = error.map { $0 as NSError }
		let d = e.flatMap { Domain(rawValue: $0.domain) }
		self.domain = d; self.code = d == nil ? nil : e?.code
		if let url, url.isFileURL, url.query == nil, url.fragment == nil, url.user == nil,
		   url.password == nil, url.host?.isEmpty != false || url.host == "localhost" {
			archive = Self.package(url.lastPathComponent)
		} else { archive = nil }
		self.bundleID = Self.identifier(bundleID)
	}

	private static func allowed(_ s: String) -> Bool {
		// Presentation metadata only. Reject URI delimiters, controls, paths,
		// key-like strings/long opaque segments; choose omission over echoing.
		guard !s.isEmpty, s.utf8.count <= 120, !s.hasPrefix("."), !s.contains(".."),
			  s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. ")).contains($0) })
		else { return false }
		let lower = s.lowercased()
		let sensitive = ["cookie", "token", "bearer", "password", "secret", "credential", "privatekey",
						 "authorization", "api_key", "apikey", ".p12", ".pem", "eyj", "ghp_", "github_pat", "-----"]
		return !sensitive.contains(where: lower.contains) && !s.split(whereSeparator: { ".-_ ".contains($0) }).contains(where: { $0.utf8.count > 28 })
	}
	private static func package(_ s: String?) -> String? {
		guard let s, allowed(s), s.lowercased().hasSuffix(".ipa") || s.lowercased().hasSuffix(".tipa") else { return nil }
		return s
	}
	private static func identifier(_ s: String?) -> String? {
		guard let s, allowed(s), s.contains("."), !s.hasSuffix("."),
			  s.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 })
		else { return nil }
		return s
	}

	private enum CodingKeys: String, CodingKey { case domain, code, archive, bundleID }
	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		domain = try c.decodeIfPresent(Domain.self, forKey: .domain)
		code = domain == nil ? nil : try c.decodeIfPresent(Int.self, forKey: .code)
		archive = Self.package(try c.decodeIfPresent(String.self, forKey: .archive))
		bundleID = Self.identifier(try c.decodeIfPresent(String.self, forKey: .bundleID))
	}
}
