// Optional host benchmark. Compile with the same production source list as
// Tests/Diagnostics/run.sh. Only synthetic data, no external services.
import Foundation

@main struct Bench {
    static func main() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FeatherRingBench-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:path) }
        let writer = DiagnosticRing(root:path,limit:25_000_000)
        let known = UUID(uuidString:"10000000-0000-0000-0000-000000000001")!
        let absent = UUID(uuidString:"20000000-0000-0000-0000-000000000002")!
        let rare = UUID(uuidString:"30000000-0000-0000-0000-000000000003")!
        let date = Date(timeIntervalSince1970:123456.0)
        func job(_ id:UUID) -> JobRecord {
            JobRecord(id:id,kind:.download,title:"",startedAt:date,updatedAt:date,
                      stage:"Downloading",current:123,total:1_000,unit:.bytes)
        }
        let normal = job(known), target = job(rare)
        for batch in 0..<100 {
            let events = (0..<160).map { n in
                DiagnosticEvent(.sample,record: batch == 0 && n == 0 ? target : normal,rate:10,at:date)
            }
            try writer.append(events)
        }
        let bytes = try writer.summary().usedBytes
        print("records=16000 allocated=\(bytes)")
        for (name,filter,count) in [("absent",DiagnosticFilter(job:absent),0),
                                    ("rare",DiagnosticFilter(job:rare),1),
                                    ("recent",DiagnosticFilter(job:known),100)] {
            // Fresh reader per scenario; filesystem cache already warm in both builds.
            let reader = JobDiagnostics(root:path,limit:25_000_000,defaults:nil)
            var times:[Double]=[]
            for _ in 0..<9 {
                let start = ProcessInfo.processInfo.systemUptime
                let result = try await reader.page(filter,count:100)
                precondition(result.count == count && result.allSatisfy { $0.event.job == filter.job })
                times.append(ProcessInfo.processInfo.systemUptime-start)
            }
            print("query=\(name) cold=\(times[0]) warm8=\(Array(times.dropFirst()))")
        }
    }
}
