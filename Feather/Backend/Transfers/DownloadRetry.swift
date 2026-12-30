import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// No URL, credential, ETag or resume blob belongs in the application's retry journal.
struct DownloadRetryToken:Codable {
    let identity:InboxIdentity
    let generation:Int
    let validator:DownloadValidator?
    var valid:Bool {identity.valid && (0...3).contains(generation) && (validator?.valid ?? true)}
}
struct DownloadValidator:Codable,Equatable {
    let digest:String // digest of exact response URL + strong quoted validator
    let length:Int64
    var valid:Bool {InboxIdentity.digest(digest) && length>0}
}
enum DownloadRetry {
    static let maxRetries=3,window:TimeInterval=1800
    enum Decision:Equatable {case permanent,exhausted,scheduled(Date,deadline:Date)}
    static func transient(status:Int?,error: NSError?)->Bool {
        if let status {return [408,429,500,502,503,504].contains(status)}
        guard let error,error.domain==NSURLErrorDomain else{return false}
        return [NSURLErrorTimedOut,NSURLErrorCannotFindHost,NSURLErrorCannotConnectToHost,NSURLErrorNetworkConnectionLost,
                NSURLErrorDNSLookupFailed,NSURLErrorNotConnectedToInternet].contains(error.code)
    }
    static func after(_ header:String?,now:Date)->TimeInterval? {
        guard let raw=header?.trimmingCharacters(in:.whitespaces),!raw.isEmpty,raw.utf8.count<=96 else{return nil}
        if raw.utf8.allSatisfy({(48...57).contains($0)}) {return Double(raw) ?? .infinity}
        let f=DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.timeZone=TimeZone(secondsFromGMT:0)
        f.dateFormat="EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'";f.isLenient=false
        return f.date(from:raw).map{max(0,$0.timeIntervalSince(now))}
    }
    static func plan(previous:Int,deadline:Date?,transient:Bool,retryAfter:String?,now:Date,jitter:Double)->Decision {
        guard transient else{return .permanent}
        let end=min(deadline ?? now.addingTimeInterval(window),now.addingTimeInterval(window))
        guard (0..<maxRetries).contains(previous),now<end else{return .exhausted}
        let delay=max(after(retryAfter,now:now) ?? 0,4*pow(2,Double(previous))*(0.75+min(1,max(0,jitter))*0.5))
        guard delay.isFinite,delay<=end.timeIntervalSince(now) else{return .exhausted}
        return .scheduled(now.addingTimeInterval(delay),deadline:end)
    }
    static func strongTag(_ raw:String?)->String? {
        guard let s=raw,s.count>=2,s.utf8.count<=256,s.first=="\"",s.last=="\"",
              s.dropFirst().dropLast().utf8.allSatisfy({$0==33 || (35...126).contains($0)}) else{return nil}
        return s
    }
    static func total(_ response:HTTPURLResponse)->Int64? {
        guard (response.value(forHTTPHeaderField:"Content-Encoding") ?? "identity").lowercased()=="identity" else{return nil}
        if response.statusCode==206,let r=response.value(forHTTPHeaderField:"Content-Range"),r.hasPrefix("bytes "),
           let n=r.split(separator:"/").last.flatMap({Int64($0)}),n>0 {return n}
        if response.statusCode==200,let n=response.value(forHTTPHeaderField:"Content-Length").flatMap(Int64.init),n>0{return n}
        return nil
    }
    enum Probe {case same,changed,unknown}
    static func probe(_ response:HTTPURLResponse?,url:URL,tag:String,length:Int64)->Probe {
        guard let r=response,r.url==url else{return .unknown}
        if r.statusCode==412{return .changed}
        guard r.statusCode==200,let t=strongTag(r.value(forHTTPHeaderField:"ETag")),let n=total(r) else{return .unknown}
        return t==tag && n==length ? .same:.changed
    }
}
