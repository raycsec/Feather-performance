import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A single operation's local, non-serializable file generation. Never a
/// fingerprint of a password or a private key. Names are private to the app.
private struct CredentialGeneration:Equatable,Sendable {
    let device:dev_t, inode:ino_t, count:nlink_t, mode:mode_t, uid:uid_t, gid:gid_t, size:off_t
    let changeS:Int, changeN:Int, writeS:Int, writeN:Int
    init(_ s:stat) {
        device=s.st_dev;inode=s.st_ino;count=s.st_nlink;mode=s.st_mode;uid=s.st_uid;gid=s.st_gid;size=s.st_size
        #if canImport(Darwin)
        let c=s.st_ctimespec,m=s.st_mtimespec
        #else
        let c=s.st_ctim,m=s.st_mtim
        #endif
        changeS=c.tv_sec;changeN=c.tv_nsec;writeS=m.tv_sec;writeN=m.tv_nsec
    }
    static func current(_ url:URL)->Self? {
        PublicSigningInputs.withStableFile(url,max:16<<20) { fd,_ in
            var x=stat();return fstat(fd,&x)==0 ? Self(x) : nil
        }
    }
}

struct CredentialRecovery:Sendable {
    private let profileURL:URL,keyURL:URL,profileGeneration:CredentialGeneration,keyGeneration:CredentialGeneration
    // In memory only for this one request; not Codable, logged or passed to another service.
    private let verifiedPassword:String
    private let certificateStart:Date,certificateEnd:Date,profileStart:Date,profileEnd:Date

    static func canReadIdentityFile(_ url:URL?)->Bool { url.flatMap(CredentialGeneration.current) != nil }

    /// No write and no alternate password attempt. Proof covers only the current
    /// selected identity, not any app target or any permission to sign or install.
    static func prepare(profile:URL,key:URL,password:String,confirmEmpty:Bool=false,now:Date=Date()) throws -> Self {
        // A blank default field is not an attempt. A stale "empty" checkbox
        // alongside newly entered text is not a consistent decision either.
        guard confirmEmpty == password.isEmpty else { throw CancellationError() }
        guard let p=CredentialGeneration.current(profile),let k=CredentialGeneration.current(key) else {
            throw SigningIdentityProblem.fileUnavailable
        }
        let r=PublicSigningInputs.inspect(profile,key:key,credential:.available(password))
        if let error=r.identityProblem { throw error }
        if let error=r.profileProblem { throw error }
        guard let leaf=r.identity else { throw SigningIdentityProblem.unreadableLeaf }
        guard let issued=r.profile?["CreationDate"] as? Date,let expires=r.profile?["ExpirationDate"] as? Date,
              (r.profile?["Platform"] as? [String])?.contains("iOS")==true,let allowed=r.allowed,
              let grant=r.grants?["application-identifier"] as? String,!grant.isEmpty,
              ReviewedSigningMaterial(r) != nil else { throw SigningIdentityProblem.profileUnreadable }
        guard allowed.contains(leaf.sha256) else { throw SigningIdentityProblem.certificateNotListed }
        guard r.summary(now:now).permitsConfirmation else {
            throw ((now<leaf.start || now>=leaf.end) ? SigningIdentityProblem.certificateDate : SigningIdentityProblem.profileDate)
        }
        guard CredentialGeneration.current(profile)==p,CredentialGeneration.current(key)==k else { throw SigningIdentityProblem.selectionChanged }
        return Self(profileURL:profile,keyURL:key,profileGeneration:p,keyGeneration:k,verifiedPassword:password,certificateStart:leaf.start,
                    certificateEnd:leaf.end,profileStart:issued,profileEnd:expires)
    }

    /// Invoked under the single product certificate-write lock, with the live,
    /// persisted row and app-only file locations checked again by the caller.
    @MainActor func commit(profile:URL,key:URL,now:Date=Date(),requireLiveMissing:@MainActor ()throws->Void,
                           addIfAbsent:@MainActor (Data)throws->Void)throws {
        try Task.checkCancellation()
        try requireLiveMissing()
        guard now >= certificateStart && now < certificateEnd else { throw SigningIdentityProblem.certificateDate }
        guard now >= profileStart && now < profileEnd else { throw SigningIdentityProblem.profileDate }
        guard profile==profileURL,key==keyURL,CredentialGeneration.current(profile)==profileGeneration,
              CredentialGeneration.current(key)==keyGeneration else { throw SigningIdentityProblem.selectionChanged }
        try Task.checkCancellation()
        try addIfAbsent(Data(verifiedPassword.utf8))
    }
}
