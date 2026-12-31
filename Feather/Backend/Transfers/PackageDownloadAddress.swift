import Foundation

/// Input validation only: no I/O, no guessed asset, and no extension/MIME requirement.
/// The original path/query are handed intact to URLSession; signed URL tokens are
/// never included in an alert, error or saved diagnostics.
enum PackageDownloadAddress {
    enum InputError: Error, Equatable { case invalidAddress, releasePage }

    static func manual(_ raw: String) throws -> URL {
        guard raw.utf8.count <= 16_448 else { throw InputError.invalidAddress }
        let s=raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.utf8.count<=16_384,
              !s.unicodeScalars.contains(where:{ CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let u=URL(string:s), let scheme=u.scheme?.lowercased(), ["https","http"].contains(scheme),
              let host=u.host, !host.isEmpty, u.port.map({(1...65535).contains($0)}) != false else { throw InputError.invalidAddress }
        // A release page contains an HTML list; it is unsafe to guess which asset was
        // intended. latest/download and releases/download remain valid direct endpoints.
        let path=u.path.split(separator:"/")
        if ["github.com","www.github.com"].contains(host.lowercased()), path.count>=3, path[2]=="releases",
           (path.count==3 || path[3]=="tag" || path[3]=="expanded_assets" || (path.count==4 && path[3]=="latest")) {
            throw InputError.releasePage
        }
        return u
    }

    /// Handles an ordinary feather://install/https://… form and a single, URL-encoded
    /// feather://install?url=… parameter. Refuse ambiguous hosts, schemes and duplicate
    /// parameters. An outer wrapper is decoded once only; never unescape an inner query.
    static func external(_ outer: URL) throws -> URL {
        guard outer.absoluteString.utf8.count<=32_768, outer.scheme?.lowercased()=="feather",
              outer.host?.lowercased()=="install", outer.port==nil, outer.user==nil, outer.password==nil,
              let c=URLComponents(url:outer,resolvingAgainstBaseURL:false) else {throw InputError.invalidAddress}
        let text:String
        if c.percentEncodedPath.isEmpty || c.percentEncodedPath=="/" {
            guard c.fragment==nil, let qs=c.queryItems, qs.count==1, qs[0].name=="url",let v=qs[0].value else {throw InputError.invalidAddress}
            text=v
        } else {
            guard c.percentEncodedPath.hasPrefix("/") else {throw InputError.invalidAddress}
            let raw=String(c.percentEncodedPath.dropFirst())
            if raw.lowercased().hasPrefix("https://") {
                text=raw+(c.percentEncodedQuery.map{"?"+$0} ?? "")+(c.percentEncodedFragment.map{"#"+$0} ?? "")
            } else {
                guard c.percentEncodedQuery==nil,c.percentEncodedFragment==nil,let decoded=raw.removingPercentEncoding else {throw InputError.invalidAddress}
                text=decoded
            }
        }
        let u=try manual(text)
        guard u.scheme?.lowercased()=="https" else {throw InputError.invalidAddress}
        return u
    }

    // The app's persistent retry token stores only DownloadManager's hashed row key,
    // never this transient string. A different version must not attach to a live job
    // started for another version of the same source app.
    static func sourceRowKey(current: String, selectedID: String?, currentID: String?, selectedURL: URL, currentURL: URL?) -> String {
        guard let selectedID,selectedID != currentID || selectedURL != currentURL else {return current}
        return current+"\u{1f}"+selectedID+"\u{1f}"+selectedURL.absoluteString
    }
}
