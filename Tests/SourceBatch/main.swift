import Foundation
private enum Fault: Error { case recorded }
actor Recorder {
    var active=0, peak=0, calls=[String:Int]()
    func enter(_ s:String){active += 1;peak=max(peak,active);calls[s,default:0] += 1}
    func leave(){active -= 1}
    func values() -> (Int,Int,[String:Int]) {(active,peak,calls)}
}
@main enum Test {
    static func main() async throws {
        let urls=(0..<12).map{URL(string:"https://example.invalid/\($0)")!}
        let recorder=Recorder()
        let result = try await SourceBatch.load([urls[0]]+urls+[urls[2]],maxConcurrent:99) { u -> Int in
            let i=Int(u.lastPathComponent)!;await recorder.enter(u.absoluteString)
            try await Task.sleep(nanoseconds:UInt64(12-i)*1000000)
            await recorder.leave()
            if i==5{throw Fault.recorded};return i
        }
        let (end,peak,calls)=await recorder.values()
        precondition(end==0 && peak>1 && peak<=4 && calls.count==12 && calls.values.allSatisfy{$0==1})
        precondition(result.rejectedCount==1 && result.ordered.map(\.value)==Array(0..<12).filter{$0 != 5})
        let stopped=Recorder()
        let task=Task { try await SourceBatch.load(urls,maxConcurrent:2) { u -> Int in
            await stopped.enter(u.absoluteString)
            do{try await Task.sleep(nanoseconds:10_000_000_000)}
            catch{await stopped.leave();throw error}
            await stopped.leave();return 1
        }}
        var ready=false
        for _ in 0..<200 { if await stopped.values().0==2{ready=true;break};try await Task.sleep(nanoseconds:5_000_000) }
        precondition(ready);task.cancel()
        do{_ = try await task.value;preconditionFailure("cancelled batch committed")}catch is CancellationError{}
        let (remaining,cap,started)=await stopped.values();precondition(remaining==0 && cap==2 && started.count==2)
        print("PASS: explicit source import concurrency, input order, duplicate URLs, partial failures, task cancellation and no new fetch after stop")
    }
}
