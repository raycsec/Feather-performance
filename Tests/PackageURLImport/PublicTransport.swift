import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// No credentials are accepted by this read-only probe. Redirect locations, query strings,
// response bodies, and names outside these three public cases do not enter the report.
final class TransportProbe: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let output: URL
    let done=DispatchSemaphore(value:0), ended=DispatchSemaphore(value:0)
    var result:[String:Any]=[:], redirects:[Int]=[]
    init(output: URL) { self.output=output }
    func urlSession(_ session: URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        redirects.append(response.statusCode)
        guard request.url?.scheme=="https",let host=request.url?.host?.lowercased(),
              ["github.com","release-assets.githubusercontent.com","objects.githubusercontent.com"].contains(host) else { completionHandler(nil); return }
        completionHandler(request)
    }
    func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        guard let h=downloadTask.response as? HTTPURLResponse else{return}
        var src=stat(), dst=stat()
        let statOK=lstat(location.path,&src)==0
        result=["status":h.statusCode,"mime":h.mimeType ?? "","finalHost":h.url?.host ?? "",
                "redirects":redirects,"taskBytes":downloadTask.countOfBytesReceived,"responseBytes":h.expectedContentLength,
                "temporaryFileSize":statOK ? Int64(src.st_size) : -1,"temporaryFileLinks":statOK ? Int(src.st_nlink) : -1]
        do {
            // Use the app's production rename/fsync/receipt/claim APIs during the real
            // URLSession temporary-file callback. Only the collector copy leaves the sandbox.
            let dir=location.deletingLastPathComponent().appendingPathComponent("Feather-URL-witness-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
            defer { try? FileManager.default.removeItem(at:dir) }
            result["sameFilesystem"]=statOK && lstat(dir.path,&dst)==0 && dst.st_dev==src.st_dev
            let inbox=DownloadInbox(root:dir.appendingPathComponent("inbox"))
            let id=InboxIdentity(jobID:UUID(),rowKey:String(repeating:"a",count:64),manual:true,source:nil)
            let receipt=try inbox.receive(systemFile:location,identity:id,response:TransferResponse(http:h))
            let claim=try inbox.claim(receipt)
            defer { try? inbox.release(claim,retain:false) }
            try FileManager.default.copyItem(at:claim.file,to:output)
            result=["status":h.statusCode,"receiptBytes":receipt.bytes,"generation":receipt.generation ?? 0,
                    "sameJob":claim.receipt.identity.jobID==id.jobID,"hasPublication":claim.receipt.publication != nil,"mime":h.mimeType ?? "", "finalHost":h.url?.host ?? "",
                    "actualBytes":try output.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? -1,
                    "reportedBytes":downloadTask.countOfBytesReceived, "redirects":redirects]
        } catch {
            if let issue=error as? InboxError { result["inboxError"]=String(describing:issue) }
            result["handoffErrorCode"]=(error as NSError).code
        }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        if let error { result["errorCode"]=(error as NSError).code};done.signal()
    }
    func urlSession(_ session:URLSession,didBecomeInvalidWithError error:Error?) { ended.signal() }
}
@main enum PublicTransport {
    static func tryWithoutError(_ raw:String) -> URL? { try? PackageDownloadAddress.manual(raw) }
    static func main() throws {
        let raw=CommandLine.arguments[1], out=URL(fileURLWithPath:CommandLine.arguments[2])
        guard !FileManager.default.fileExists(atPath:out.path) else {exit(2)}
        guard let url=URL(string:raw),url.scheme=="https",url.host=="github.com",url.user==nil,url.password==nil,
              url.query==nil,url.fragment==nil,url.path.hasPrefix("/raycsec/IMUNavigator/releases/") else {exit(2)}
        // The release page is a transport negative control only (P9 rejects known
        // GitHub landing pages in the manual form). Asset URLs go through its actual parser.
        if url.path.hasPrefix("/raycsec/IMUNavigator/releases/download/") {
            precondition(tryWithoutError(raw)?.absoluteString==url.absoluteString)
        }
        let d=TransportProbe(output:out), c=URLSessionConfiguration.ephemeral
        c.urlCache=nil;c.httpCookieStorage=nil;c.urlCredentialStorage=nil;c.timeoutIntervalForRequest=30;c.timeoutIntervalForResource=100
        let s=URLSession(configuration:c,delegate:d,delegateQueue:nil)
        s.downloadTask(with:url).resume()
        guard d.done.wait(timeout:.now()+120) == .success else {s.invalidateAndCancel();_ = d.ended.wait(timeout:.now()+5);exit(3)}
        // Wait for final delegate teardown too: Linux FoundationNetworking's
        // libcurl multi-handle finishes asynchronously after the last download.
        s.finishTasksAndInvalidate()
        guard d.ended.wait(timeout:.now()+8) == .success else {exit(4)}
        print(String(decoding:try JSONSerialization.data(withJSONObject:d.result,options:[.sortedKeys]),as:UTF8.self))
    }
}
