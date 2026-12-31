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
