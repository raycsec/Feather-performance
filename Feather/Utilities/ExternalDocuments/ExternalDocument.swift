// Classification of one expressly selected, read-only local file. A type is never proof of trust.
// No file contents, names, paths, credentials, URL parameters, or digests are logged/persisted here.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum ExternalDocumentKind: String, Sendable {
    case appArchive, zip, plist, certificate, publicKey, pkcs12, profile, privateMaterial
    case unknown, damaged, ambiguous, limited, unavailable, cancelled
    var guidance: String { NSLocalizedString("document." + rawValue, tableName:"ExternalDocuments", comment:"") }
}

private final class DocumentStop: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func cancel() { lock.lock(); flag = true; lock.unlock() }
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

private let probeStop: FARProgress = { context,_,_ in
    guard let context else { return 1 }
    return Unmanaged<DocumentStop>.fromOpaque(context).takeUnretainedValue().stopped ? 1 : 0
}
private let parseAppInfo: FARInfoProbe = { _, bytes, n, name, cap in
    guard let bytes, let name, n>0, n<=4<<20 else { return 0 }
    let data=Data(bytes:bytes,count:Int(n))
    guard let dict=(try? PropertyListSerialization.propertyList(from:data,format:nil)) as? [String:Any],
          let id=dict["CFBundleIdentifier"] as? String, !id.isEmpty, id.utf8.count<=255,
          (dict["CFBundlePackageType"] == nil || dict["CFBundlePackageType"] as? String == "APPL"),
          let exe=dict["CFBundleExecutable"] as? String, !exe.isEmpty, !exe.utf8.contains(0),
          exe.utf8.count<Int(cap) else { return 0 }
    let c=exe.utf8CString; c.withUnsafeBufferPointer { name.update(from:$0.baseAddress!,count:c.count) }
    return 1
}

enum ExternalDocument {
    /// Per-call coordination scopes only; caller must reselect after a provider failure. No bookmarks.
    static func recognize(_ url: URL) async -> ExternalDocumentKind {
        guard url.isFileURL else { return .unavailable }
        let access=IdentityFileAccess(), stop=DocumentStop()
        return await withTaskCancellationHandler {
            do {
                return try await access.withPinned(source:url) { pin in
                    try pin.borrow { file in
                        try classify(FAIDescriptor(file),stop:stop)
                    }
                }
            } catch { return stop.stopped ? .cancelled : .unavailable }
        } onCancel: { stop.cancel(); access.cancel() }
    }

    private static func read(_ fd:Int32, _ offset:Int64, _ count:Int, stop:DocumentStop) throws -> Data {
        guard count>=0 && count<=16<<20 else { throw CocoaError(.fileReadTooLarge) }
        var data=Data(count:count)
        try data.withUnsafeMutableBytes { (p:UnsafeMutableRawBufferPointer) in
            var n=0
            while n<count {
                if stop.stopped { throw CancellationError() }
                let r=pread(fd,p.baseAddress!.advanced(by:n),min(65536,count-n),off_t(offset+Int64(n)))
                if r<0 && errno==EINTR {continue}
                guard r>0 else {throw CocoaError(.fileReadUnknown)}
                n+=r
            }
        }
        return data
    }
    private static func endOfZip(_ tail:Data)->Int? {
        guard tail.count>=22 else {return nil}
        for i in stride(from:tail.count-22,through:0,by:-1) where tail[i]==0x50 && tail[i+1]==0x4b && tail[i+2]==5 && tail[i+3]==6 {
            if i+22+Int(tail[i+20])+256*Int(tail[i+21])==tail.count{return i}
        }
        return nil
    }
    private static func classify(_ fd:Int32,stop:DocumentStop)throws -> ExternalDocumentKind {
        var st=stat()
        guard fstat(fd,&st)==0,st.st_size>=0 else {return .unavailable}
        let size=Int64(st.st_size)
        if stop.stopped {return .cancelled}
        let head=try read(fd,0,Int(min(size,512)),stop:stop)
        if head.isEmpty {return .unknown}
        let tailCount=Int(min(size,65557))
        let tail=(tailCount==head.count) ? head : try read(fd,size-Int64(tailCount),tailCount,stop:stop)
        let eocd=endOfZip(tail)
        let zipPrefix=head.starts(with:[0x50,0x4b,3,4]) || head.starts(with:[0x50,0x4b,5,6]) || head.starts(with:[0x50,0x4b,6,6])
        if zipPrefix || eocd != nil {
            guard let eocd else {return .damaged}
            if !zipPrefix && !head.allSatisfy({$0==0}) {return .ambiguous}
            // Canonical empty archive: no members and zero directory extent. No app.
            if size==Int64(tail.count) && eocd==0 && tail[4..<20].allSatisfy({$0==0}) {return .zip}
            let r=withExtendedLifetime(stop) { FARProbeDocument(fd,parseAppInfo,Unmanaged.passUnretained(stop).toOpaque(),probeStop) }
            switch r {
            case FAR_OK:return .appArchive
            case FAR_NO_APP:return .zip
            case FAR_MULTIPLE_APPS,FAR_LAYOUT:return .ambiguous
            case FAR_CANCELLED:return .cancelled
            case FAR_LIMIT,FAR_UNSUPPORTED:return .limited
            case FAR_IO:return .unavailable
            default:return .damaged
            }
        }
        func has(_ s:String)->Bool {head.starts(with:s.utf8)}
        let pem=has("-----BEGIN ")
        if pem && head.prefix(100).range(of:Data("PRIVATE KEY-----".utf8)) != nil {return .privateMaterial}
        var xml=head.drop(while:{ [0x20,0x09,0x0a,0x0d].contains($0) })
        if xml.starts(with:[0xef,0xbb,0xbf]) {xml=xml.dropFirst(3)}
        let plistMarker=has("bplist00") || (xml.first==0x3c && (head.range(of:Data("<plist".utf8)) != nil || head.range(of:Data("<!DOCTYPE plist".utf8)) != nil))
        let looksPlist=plistMarker || xml.starts(with:"<?xml".utf8)
        guard pem || head.first==0x30 || looksPlist else {return .unknown}
        let cap:Int64=(pem ? 1 : (looksPlist ? 4 : 16))<<20
        guard size<=cap else {return .limited}
        let bytes=size==Int64(head.count) ? head : try read(fd,0,Int(size),stop:stop)
        if looksPlist {
            // Only claim a plist after Foundation parses it. Never execute or apply configuration.
            var format=PropertyListSerialization.PropertyListFormat.openStep
            guard (try? PropertyListSerialization.propertyList(from:bytes,format:&format)) != nil,
                  format == (has("bplist00") ? .binary : .xml) else {return plistMarker ? .damaged : .unknown}
            return .plist
        }
        switch PublicSigningInputs.publicContainerKind(bytes) {
        case 1:return .certificate
        case 2:return .publicKey
        case 3:return .pkcs12
        default:break
        }
        if let payload=PublicSigningInputs.profilePayload(bytes) {
            guard let dict=(try? PropertyListSerialization.propertyList(from:payload,format:nil)) as? [String:Any],
                  let uuid=dict["UUID"] as? String, UUID(uuidString:uuid) != nil,
                  dict["ExpirationDate"] is Date, dict["Entitlements"] is [String:Any],
                  let teams=dict["TeamIdentifier"] as? [String], !teams.isEmpty,
                  let certs=dict["DeveloperCertificates"] as? [Data], !certs.isEmpty else {return .unknown}
            return .profile // signed container *shape*, not a trust/revocation/entitlements verdict
        }
        let knownPEM=has("-----BEGIN CERTIFICATE-----") || has("-----BEGIN PUBLIC KEY-----")
        return knownPEM ? .damaged : .unknown
    }
}
