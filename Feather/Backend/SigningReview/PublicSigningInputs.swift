import Foundation
import PublicSigningMetadata
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Private process-local inputs. None of these models participate in Codable, logging or history.
enum PublicSigningInputs {
    /// Each call pins one fresh file generation. The caller already owns the containing
    /// private stage or selected profile location; never resolve aliases or follow the leaf.
    /// A read is not a lasting identity binding; the existing CMS/leaf guard is still required.
    static func withStableFile<T>(_ url:URL, max:Int, _ body:(Int32,Int)->T?) -> T? {
        guard url.isFileURL,max>0,!url.path.utf8.contains(0) else { return nil }
        func sameGeneration(_ a:stat,_ b:stat)->Bool {
            guard a.st_dev==b.st_dev,a.st_ino==b.st_ino,a.st_mode==b.st_mode,a.st_size==b.st_size,
                  a.st_uid==b.st_uid,a.st_gid==b.st_gid,a.st_nlink==b.st_nlink else { return false }
            #if canImport(Darwin)
            let ac=a.st_ctimespec, bc=b.st_ctimespec, am=a.st_mtimespec, bm=b.st_mtimespec
            #else
            let ac=a.st_ctim, bc=b.st_ctim, am=a.st_mtim, bm=b.st_mtim
            #endif
            return ac.tv_sec==bc.tv_sec && ac.tv_nsec==bc.tv_nsec && am.tv_sec==bm.tv_sec && am.tv_nsec==bm.tv_nsec
        }
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return nil }
            let fd=open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)
            guard fd>=0 else { return nil }
            defer { _=close(fd) }
            var before=stat(),after=stat(),named=stat()
            guard fstat(fd,&before)==0,before.st_mode & mode_t(S_IFMT)==mode_t(S_IFREG),
                  before.st_nlink>0,before.st_size>0,let size=Int(exactly:before.st_size),size<=max,
                  let value=body(fd,size),fstat(fd,&after)==0,sameGeneration(before,after),
                  lstat(path,&named)==0,sameGeneration(after,named) else { return nil }
            return value
        }
    }
    static func boundedFile(_ url:URL,max:Int)->Data? {
        withStableFile(url,max:max) { fd,length in readExact(fd,length:length) }
    }
    /// fd and length belong to the same open generation checked by withStableFile.
    static func readExact(_ fd:Int32,length:Int)->Data? {
        guard length>0 else { return nil }
        var data=Data(count:length)
        let complete = data.withUnsafeMutableBytes { (buf:UnsafeMutableRawBufferPointer) -> Bool in
            guard let dst=buf.baseAddress else { return false }
            var pos=0
            while pos<length {
                let n=pread(fd,dst.advanced(by:pos),min(length-pos,256<<10),off_t(pos))
                if n<0 && errno==EINTR { continue }
                guard n>0 else { return false }
                pos+=n
            }
            return true
        }
        return complete ? data : nil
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
    private static func extractIdentity(_ data:Data,password:String) -> Result<PublicLeaf,SigningIdentityProblem> {
        // C strings cannot represent an embedded NUL. Never test an unintended truncated password.
        guard !password.utf8.contains(0) else { return .failure(.savedCredentialUnreadable) }
        var issue=PMProtectionIssue(), c = PMCertificate(); defer { pm_clear_certificate(&c) }
        let code = data.withUnsafeBytes { raw in
            password.withCString { pm_inspect_identity_detail(raw.bindMemory(to:UInt8.self).baseAddress,raw.count,$0,&c,&issue) }
        }
        guard code==PM_ID_OK else {
            switch Int(code) {
            case PM_ID_PASSWORD_OR_INTEGRITY:return .failure(.passwordOrIntegrity)
            case PM_ID_UNSUPPORTED:return .failure(protectionProblem(issue))
            case PM_ID_INTEGRITY_REQUIRED:return .failure(.missingIntegrity)
            case PM_ID_PBMAC1_UNAVAILABLE:return .failure(.pbmac1Unavailable)
            case PM_ID_INCOMPLETE:return .failure(.incompleteIdentity)
            case PM_ID_METADATA:return .failure(.unreadableLeaf)
            default:return .failure(.invalidContainer)
            }
        }
        guard let subject=c.subject, let issuer=c.issuer,let serial=c.serial,let digest=c.sha256,
              let start=c.notBefore,let end=c.notAfter else {return .failure(.unreadableLeaf)}
        let iso = ISO8601DateFormatter()
        guard let since = iso.date(from: String(cString: start)), let until = iso.date(from: String(cString: end)) else { return .failure(.unreadableLeaf) }
        return .success(PublicLeaf(subject: String(cString: subject), issuer: String(cString: issuer), serial: String(cString: serial),
                          sha256: String(cString: digest), start: since, end: until))
    }
    private static func protectionProblem(_ info:PMProtectionIssue)->SigningIdentityProblem {
        let stage:P12FailureStage
        switch Int(info.stage) {
        case PM_STAGE_INTEGRITY_UNAVAILABLE:stage = .integrityUnavailable
        case PM_STAGE_AUTHENTICATED_CONTENT:stage = .authenticatedContent
        default:stage = .unknown
        }
        let vocabulary:[(Int,P12HeaderLabel)] = [
            (PM_DECL_HMAC_SHA1,.hmacSHA1),(PM_DECL_HMAC_SHA256,.hmacSHA256),
            (PM_DECL_HMAC_SHA384,.hmacSHA384),(PM_DECL_HMAC_SHA512,.hmacSHA512),
            (PM_DECL_PBMAC1,.pbmac1),(PM_DECL_PBES2,.pbes2),(PM_DECL_PBKDF2,.pbkdf2),
            (PM_DECL_AES128,.aes128),(PM_DECL_AES192,.aes192),(PM_DECL_AES256,.aes256),
            (PM_DECL_PBE_RC2_40,.pbeRC240),(PM_DECL_PBE_RC2_128,.pbeRC2128),
            (PM_DECL_PBE_3DES,.pbe3DES),(PM_DECL_PBE_2DES,.pbe2DES)]
        let labels=vocabulary.compactMap { info.declared & UInt32($0.0) != 0 ? $0.1 : nil }
        return stage == .unknown && labels.isEmpty ? .unsupportedContainer : .unsupportedProtection(stage,labels)
    }
    /// Only a complete CMS SignedData envelope and embedded plist shape, not issuer trust.
    /// The immutable original envelope is still what the native/OS checks consume.
    static func profileDictionary(_ bytes:Data) -> Result<[String:Any],SigningIdentityProblem> {
        guard let payload=profilePayload(bytes) else {return .failure(.profileCMS)}
        var format:PropertyListSerialization.PropertyListFormat = .xml
        guard let v=try? PropertyListSerialization.propertyList(from:payload,options:[],format:&format),
              (format == .xml || format == .binary),let d=v as? [String:Any] else {return .failure(.profilePlist)}
        return .success(d)
    }
    /// Import stores an identity, not a trust decision. Check the exact password
    /// and paired private key/leaf with the same parser used for signing review.
    /// Expiration, authorization and all final-policy conditions are still
    /// independently checked when an actual signing attempt is reviewed.
    @discardableResult static func validateImport(_ profile:URL,key:URL,password:String,privateRegistration:Bool = false)throws -> [String:Any] {
        let inputs=inspect(profile,key:key,credential:.available(password))
        if let problem=inputs.identityProblem { throw problem }
        guard let identity=inputs.identity else { throw SigningIdentityProblem.unreadableLeaf }
        if let issue=inputs.profileProblem {
            if privateRegistration && issue == .profileUnreadable { throw SigningIdentityProblem.profileImportRead(.privateCopy) }
            throw issue
        }
        guard let dict=inputs.profile else {throw SigningIdentityProblem.profileUnreadable}
        guard inputs.envelopeSHA256?.count==32 else {
            throw privateRegistration ? SigningIdentityProblem.profileImportRead(.envelopeDigest) : .profileUnreadable
        }
        guard let members=inputs.allowed else {throw SigningIdentityProblem.profileField(.certificates)}
        guard members.contains(identity.sha256) else {throw SigningIdentityProblem.certificateNotListed}
        return dict
    }
    static func inspect(_ profile: URL?, key: URL?, password: String?) -> ReviewInputs {
        inspect(profile,key:key,credential:password.map(ReviewCredential.available) ?? .unavailable(.secretMissing))
    }
    static func inspect(_ profile:URL?, key:URL?, credential:ReviewCredential) -> ReviewInputs {
        let envelope = profile.flatMap { boundedFile($0,max:16<<20) }
        let profileResult=envelope.map(profileDictionary) ?? .failure(.profileUnreadable)
        var profileIssue:SigningIdentityProblem?,dict:[String:Any]?
        switch profileResult {case let .success(value):dict=value;case let .failure(error):profileIssue=error}
        let digest = envelope.flatMap { data -> Data? in
            var bytes = [UInt8](repeating:0,count:32)
            let ok = data.withUnsafeBytes { pm_profile_digest($0.bindMemory(to:UInt8.self).baseAddress,$0.count,&bytes) }
            return ok == 1 ? Data(bytes) : nil
        }
        var cert:PublicLeaf?,problem:SigningIdentityProblem?
        switch credential {
        case let .unavailable(reason):problem=reason
        case let .available(password):
            if let url=key, let bytes=boundedFile(url,max:16<<20) {
                switch extractIdentity(bytes,password:password) {
                case let .success(leaf):cert=leaf
                case let .failure(reason):problem=reason
                }
            } else { problem = .fileUnavailable }
        }
        let allowed = dict?["DeveloperCertificates"] as? [Data]
        let digests: [String]?
        if let allowed, !allowed.isEmpty, allowed.count <= 128 {
            // Only complete DER certificates participate. Display formatting or a
            // non-leaf chain subject has no bearing on the selected leaf's digest.
            let hashes:[String] = allowed.compactMap { der in
                var out=[UInt8](repeating:0,count:32)
                let ok=der.withUnsafeBytes { pm_certificate_digest($0.bindMemory(to:UInt8.self).baseAddress,$0.count,&out) }
                return ok==1 ? out.map { String(format:"%02X",$0) }.joined() : nil
            }
            digests = hashes.count == allowed.count ? hashes : nil
        } else { digests = nil }
        if let dict,let field=ReviewClaims.invalidProvisionField(dict,parsedMembers:digests) {profileIssue = .profileField(field)}
        return ReviewInputs(profile: dict, identity: cert, allowed: digests, envelopeSHA256:digest,identityProblem:problem,profileProblem:profileIssue,
                            hasRecoverablePrivateFile:problem == .secretMissing && CredentialRecovery.canReadIdentityFile(key))
    }
}
