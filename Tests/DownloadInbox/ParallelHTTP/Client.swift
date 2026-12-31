// Separate from the retry/receipt oracle. Four distinct GETs in one ephemeral URLSession.
// Never creates an extra session for the same transfer or fabricates daemon reattachment.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main enum Check {
    enum Failure: Error { case policy, response, bytes }
    static func main() async throws {
        let port=CommandLine.arguments[1], wide=CommandLine.arguments[2]=="wide"
        guard DownloadSessionBudget.http1Ceiling(configured:1,roomy:true,cores:8)==1,
              DownloadSessionBudget.http1Ceiling(configured:6,roomy:true,cores:2)==2,
              DownloadSessionBudget.http1Ceiling(configured:6,roomy:false,cores:8)==2 else { throw Failure.policy }
        let c=URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost=DownloadSessionBudget.http1Ceiling(configured:c.httpMaximumConnectionsPerHost,roomy:wide,cores:6)
        c.timeoutIntervalForResource=12
        let session=URLSession(configuration:c)
        defer { session.invalidateAndCancel() }
        try await withThrowingTaskGroup(of:Void.self) { group in
            for index in 0..<4 {
                group.addTask {
                    let u=URL(string:"http://127.0.0.1:\(port)/\(index)")!
                    let (temp,r)=try await session.download(from:u)
                    defer { try? FileManager.default.removeItem(at:temp) }
                    guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.response }
                    guard try Data(contentsOf:temp)==Data(repeating:UInt8(index),count:64*1024) else { throw Failure.bytes }
                }
            }
            try await group.waitForAll()
        }
        print("PASS: four independent complete URLSession GETs; configured HTTP/1.1 ceiling \(c.httpMaximumConnectionsPerHost)")
    }
}
