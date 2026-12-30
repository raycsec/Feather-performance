import Foundation
import PublicSigningMetadata

/// Private process-local inputs. None of these models participate in Codable, logging or history.
enum PublicSigningInputs {
    static func boundedFile(_ url: URL, max: Int) -> Data? {
        guard let v = try? url.resourceValues(forKeys: [.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey]),
              v.isRegularFile == true, v.isSymbolicLink == false, let n = v.fileSize, n > 0, n <= max,
              let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        guard let d = try? f.read(upToCount: max+1), d.count == n else { return nil }; return d
    }
    static func profilePayload(_ url: URL) -> Data? {
        guard let data = boundedFile(url, max: 16<<20) else { return nil }
        return profilePayload(data)
    }
    static func publicContainerKind(_ data: Data) -> Int {
        data.withUnsafeBytes { Int(pm_public_container_kind($0.bindMemory(to: UInt8.self).baseAddress,$0.count)) }
    }
    static func profilePayload(_ data: Data) -> Data? {
        var bytes: UnsafeMutablePointer<UInt8>?, n = 0
        let ok = data.withUnsafeBytes { pm_profile_content($0.bindMemory(to: UInt8.self).baseAddress,$0.count,&bytes,&n) }
        defer { pm_free(bytes) }
        guard ok == 1, let bytes else { return nil }; return Data(bytes: bytes, count: n)
    }
    private static func extract(_ data: Data, password: String?) -> PublicLeaf? {
        var c = PMCertificate(); defer { pm_clear_certificate(&c) }
        let ok = data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self).baseAddress
            if let password { return password.withCString { pm_identity(p,raw.count,$0,&c) } }
            return pm_certificate(p,raw.count,&c)
        }
        guard ok == 1, let subject = c.subject, let issuer = c.issuer, let serial = c.serial, let digest = c.sha256,
              let start = c.notBefore, let end = c.notAfter else { return nil }
        let iso = ISO8601DateFormatter()
        guard let since = iso.date(from: String(cString: start)), let until = iso.date(from: String(cString: end)) else { return nil }
        return PublicLeaf(subject: String(cString: subject), issuer: String(cString: issuer), serial: String(cString: serial),
                          sha256: String(cString: digest), start: since, end: until)
    }
    static func inspect(_ profile: URL?, key: URL?, password: String?) -> ReviewInputs {
        let envelope = profile.flatMap { boundedFile($0,max:16<<20) }
        let profileData = envelope.flatMap { profilePayload($0) }
        let digest = envelope.flatMap { data -> Data? in
            var bytes = [UInt8](repeating:0,count:32)
            let ok = data.withUnsafeBytes { pm_profile_digest($0.bindMemory(to:UInt8.self).baseAddress,$0.count,&bytes) }
            return ok == 1 ? Data(bytes) : nil
        }
        let dict = profileData.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String:Any] }
        let cert = key.flatMap { boundedFile($0, max: 16<<20) }.flatMap { bytes in password.flatMap { extract(bytes,password:$0) } }
        let allowed = dict?["DeveloperCertificates"] as? [Data]
        let digests: [String]?
        if let allowed, !allowed.isEmpty, allowed.count <= 128 {
            let hashes = allowed.compactMap { extract($0,password:nil)?.sha256 }
            digests = hashes.count == allowed.count ? hashes : nil
        } else { digests = nil }
        return ReviewInputs(profile: dict, identity: cert, allowed: digests, envelopeSHA256:digest)
    }
}
