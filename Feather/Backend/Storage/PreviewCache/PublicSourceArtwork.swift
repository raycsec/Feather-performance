// Only invoked from an explicitly subscribed source. NEVER publish a Nuke
// cache entry: its original redirect/credentials/cache policy are unknown.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum PublicArtworkResponse {
    // A public GitHub raw file fetched without credentials may be cached
    // for at most its explicit freshness lifetime. Unknown policy => pixels
    // may serve this view, but no Files write. Never store response headers.
    static func expiry(_ r:HTTPURLResponse, now:Date = Date()) -> Date? {
        guard r.statusCode == 200 else { return nil }
        func header(_ name:String) -> String? { r.value(forHTTPHeaderField:name)?.lowercased() }
        for name in ["Set-Cookie","Set-Cookie2","WWW-Authenticate","Proxy-Authenticate","Content-Disposition","Pragma"] {
            if header(name) != nil { return nil }
        }
        guard header("Access-Control-Allow-Origin")=="*",header("Access-Control-Allow-Credentials")==nil else {return nil}
        if let vary=header("Vary"), !vary.split(separator:",").allSatisfy({
            ["origin","accept-encoding","accept","authorization"].contains($0.trimmingCharacters(in:.whitespaces))
        }) { return nil }
        guard let value=header("Cache-Control") else { return nil }
        var maxAge:Int?
        for field in value.split(separator:",") {
            let parts=field.split(separator:"=",maxSplits:1).map { $0.trimmingCharacters(in:.whitespaces) }
            switch parts.first {
            case "public","immutable","must-revalidate": guard parts.count==1 else { return nil }
            case "max-age":
                guard maxAge==nil, parts.count==2, let n=Int(parts[1]), n>0 else { return nil }
                maxAge=n
            default: return nil // includes private, no-store, no-cache and unknown directives
            }
        }
        guard let maxAge, let age=Int(header("Age") ?? "0"), age>=0, age<maxAge else { return nil }
        return now.addingTimeInterval(TimeInterval(min(300,maxAge-age)))
    }
}

#if canImport(ImageIO) && !os(Linux)
private final class NoArtworkRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge,
                    completionHandler:@escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session:URLSession, task:URLSessionTask, didReceive challenge:URLAuthenticationChallenge,
                    completionHandler:@escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
                          ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

enum PublicSourceArtwork {
    private static let gate=NoArtworkRedirect()
    private static let session:URLSession = {
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil; config.urlCredentialStorage=nil; config.httpCookieStorage=nil
        config.httpShouldSetCookies=false; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost=2;config.timeoutIntervalForRequest=15;config.timeoutIntervalForResource=25
        return URLSession(configuration:config,delegate:gate,delegateQueue:nil)
    }()

    static func candidate(_ source:URL?, _ icon:URL) -> Bool {
        guard let source else { return false }
        return fpc_public_icon_pair(source.absoluteString,icon.absoluteString) != 0
    }
    static func thumbnail(_ source:URL, _ icon:URL) async -> Data? {
        guard candidate(source,icon) else { return nil }
        return await PublicPreviewCache.shared.sourceIcon(key:"source-pixels-180-v1:"+icon.absoluteString) {
            do {
                let (stream,response)=try await session.bytes(from:icon,delegate:gate)
                defer { stream.task.cancel() }
                let limit=512*1024
                guard let http=response as? HTTPURLResponse,http.statusCode==200,response.url==icon,
                      let mime=http.mimeType,["image/png","image/jpeg"].contains(mime),
                      response.expectedContentLength<=Int64(limit) else { return nil }
                let expiration=PublicArtworkResponse.expiry(http)
                var data=Data()
                if response.expectedContentLength>0 {data.reserveCapacity(Int(response.expectedContentLength))}
                for try await byte in stream {
                    guard data.count<limit else { return nil }
                    data.append(byte)
                }
                guard let flat=PreviewArtworkPixels.thumbnail(data,mime:mime) else { return nil }
                // Never grow disk footprint over the original to retain a small icon.
                return .init(bytes:flat,expires:flat.count<=data.count ? expiration : nil)
            } catch { return nil }
        }
    }
}
#endif
