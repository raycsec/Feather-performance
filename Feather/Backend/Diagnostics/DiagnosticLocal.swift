// Device-only diagnostics. No API here accepts raw error text, a source address,
// credentials, HTTP metadata or arbitrary filesystem paths. All shared exports
// omit the entire object unless the user explicitly selects the local-details option.
import Foundation

struct DiagnosticLocal: Codable, Equatable, Sendable {
	enum Domain: String, Codable { case snapshotRestore = "Feather.SnapshotRestore", reviewedSigner = "Feather.ReviewedSigner", cocoa = "NSCocoaErrorDomain", posix = "NSPOSIXErrorDomain", url = "NSURLErrorDomain", osStatus = "NSOSStatusErrorDomain", provider = "NSFileProviderErrorDomain", archive = "Feather.ArchiveIO", snapshot = "Feather.SnapshotIPA", eligibility = "Feather.InstallEligibility" }
	let domain: Domain?
	let code: Int?
	let archive: String?
	let relativePath: String?
	let bundleID: String?
    let archiveRead:ArchiveReadLocation?

	var isEmpty: Bool { domain == nil && archive == nil && bundleID == nil }

	init(archive url: URL? = nil, bundleID: String? = nil, error: Error? = nil) {
		let e = error.map { $0 as NSError }
		let signer = error as? ReviewedSignerFailure
        let d = e.flatMap { Domain(rawValue: $0.domain) }
		self.domain = d; self.code = d == nil ? nil : e?.code
        self.archiveRead = ArchiveReadLocation(e)
		if let url, url.isFileURL, url.query == nil, url.fragment == nil, url.user == nil,
		   url.password == nil, url.host?.isEmpty != false || url.host == "localhost" {
			archive = Self.package(url.lastPathComponent)
			let folder = url.deletingLastPathComponent().lastPathComponent
			if let archive, Self.allowed(folder), !folder.hasPrefix("."), UUID(uuidString: folder) == nil {
				relativePath = folder + "/" + archive
			} else { relativePath = nil }
		} else { archive = nil
            if archiveRead != nil { relativePath=Self.archiveMember(e?.userInfo["FeatherArchiveMember"] as? String) }
            else { relativePath=signer?.member }
        }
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
	// Accept only a bounded, unambiguous relative member under the accepted archive root.
    // A rejected/sensitive name is omitted; offset and record type still remain useful.
    private static func archiveMember(_ s:String?)->String? {
        guard let s,s.utf8.count<=512 else{return nil}
        let parts=s.components(separatedBy:"/")
        guard parts.count<=16,parts.first=="Payload",parts.allSatisfy(allowed) else{return nil}
        return s
    }
    private static func package(_ s: String?) -> String? {
		guard let s, allowed(s), ["ipa", "tipa", "zip"].contains((s as NSString).pathExtension.lowercased()) else { return nil }
		return s
	}
	private static func identifier(_ s: String?) -> String? {
		guard let s, allowed(s), s.contains("."), !s.hasSuffix("."),
			  s.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 })
		else { return nil }
		return s
	}

	private enum CodingKeys: String, CodingKey { case domain, code, archive, bundleID, relativePath, archiveRead }
	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		domain = try c.decodeIfPresent(Domain.self, forKey: .domain)
		code = domain == nil ? nil : try c.decodeIfPresent(Int.self, forKey: .code)
		archive = Self.package(try c.decodeIfPresent(String.self, forKey: .archive))
		bundleID = Self.identifier(try c.decodeIfPresent(String.self, forKey: .bundleID))
		archiveRead = domain == .archive ? try c.decodeIfPresent(ArchiveReadLocation.self,forKey:.archiveRead).flatMap { $0.valid ? $0:nil } :nil
        let parts = try c.decodeIfPresent(String.self, forKey: .relativePath)?.components(separatedBy: "/")
		if archiveRead != nil {relativePath=Self.archiveMember(parts?.joined(separator:"/"))}
        else if domain == .reviewedSigner { relativePath = ReviewedSignerFailure.safeMember(parts?.joined(separator:"/")) }
        else if let parts, parts.count == 2, Self.allowed(parts[0]), UUID(uuidString: parts[0]) == nil,
		   let archive, parts[1] == archive {
			relativePath = parts.joined(separator: "/")
		} else { relativePath = nil }
	}
}
