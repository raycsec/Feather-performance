// Only original test inputs on numeric loopback. Never start the app, sign, install, or read user credentials.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct ProbeFailure: Error {}
final class Collector:NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let inbox: DownloadInbox
    let key=InboxIdentity(jobID:UUID(),rowKey:String(repeating:"4",count:64),manual:true,source:nil)
    let finished=DispatchSemaphore(value:0)
    var receipt:InboxReceipt?
    var status=0
    var responseLength:Int64?
    var redirects=0
    var errorPresent=false
    var rejectedByInbox=false
    var htmlEvidence=false
    init(_ path:URL) { inbox=DownloadInbox(root:path) }
    func urlSession(_ session:URLSession, task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        redirects += 1
        guard request.url?.host=="127.0.0.1" else { completionHandler(nil);return }
        completionHandler(request)
    }
    func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        guard let h=downloadTask.response as? HTTPURLResponse else { errorPresent=true;return }
        status=h.statusCode;responseLength=h.expectedContentLength >= 0 ? h.expectedContentLength:nil
        do { receipt=try inbox.receive(systemFile:location,identity:key,response:TransferResponse(http:h)) }
        catch {
            rejectedByInbox=true
            #if !LEGACY_INBOX_WITNESS
            htmlEvidence=(error as? InboxError) == .webPageResponse
            #endif
        }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        if error != nil {errorPresent=true};finished.signal()
    }
}
guard CommandLine.arguments.count==4,let port=UInt16(CommandLine.arguments[1]),port>0,
      ["archive","redirect","redirect307","unknown","chunked","range","html","mislabeled-zip","mislabeled-text","bad-tail"].contains(CommandLine.arguments[2]) else{throw ProbeFailure()}
let scratch=URL(fileURLWithPath:CommandLine.arguments[3],isDirectory:true)
let collector=Collector(scratch.appendingPathComponent("inbox",isDirectory:true)),q=OperationQueue()
q.maxConcurrentOperationCount=1
let session=URLSession(configuration:.ephemeral,delegate:collector,delegateQueue:q)
var request=URLRequest(url:URL(string:"http://127.0.0.1:\(port)/"+CommandLine.arguments[2])!)
if CommandLine.arguments[2]=="range" { request.setValue("bytes=0-",forHTTPHeaderField:"Range") }
session.downloadTask(with:request).resume()
guard collector.finished.wait(timeout:.now()+90) == .success, !collector.errorPresent else { throw ProbeFailure() }
if collector.rejectedByInbox {
    guard collector.receipt==nil else { throw ProbeFailure() }
    print("{\"rejectedByInbox\":true,\"observedHTML\":\(collector.htmlEvidence),\"http\":\(collector.status),\"declared\":\(collector.responseLength ?? -1),\"redirects\":\(collector.redirects)}")
    exit(0)
}
guard let receipt=collector.receipt else{throw ProbeFailure()}
session.finishTasksAndInvalidate()
let claim=try collector.inbox.claim(receipt) // retain until independent byte/native checks
try collector.inbox.release(claim,retain:true)
let output:[String:Any]=["http":collector.status,"declared":collector.responseLength ?? -1,"redirects":collector.redirects,
                        "receiptBytes":receipt.bytes,"privatePayload":claim.file.path]
let data=try JSONSerialization.data(withJSONObject:output)
print(String(decoding:data,as:UTF8.self))
