// Microbenchmark for the real cache actor. Input is already metadata-free test PNG,
// not a simulation or measurement of UIKit decode, resizing, or sanitization costs.
import Foundation

@main enum PreviewBench {
    static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let source = base.appendingPathComponent("source")
        let docs = base.appendingPathComponent("Documents")
        let support = base.appendingPathComponent("Support")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let cache = PublicPreviewCache(documents: docs, support: support)
        _ = try await cache.folderURL()
        let inputs = (0..<12).map {source.appendingPathComponent("tile-\($0).png")}
        let expected = try inputs.map {try Data(contentsOf: $0)}
        var output: [String:Any] = [:]
        for (phase,category,hit) in [("cold",PreviewCategory.library,false),
                                     ("second_category_same_bytes",.bundled,false),
                                     ("warm",.library,true)] {
            let begin = ProcessInfo.processInfo.systemUptime
            for (i,input) in inputs.enumerated() {
                let data = await cache.image(category:category,key:"fixture-\(i)") {
                    precondition(!hit, "warm path rendered")
                    return try? Data(contentsOf:input)
                }
                precondition(data == expected[i])
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - begin
            let (roles,total,unknown) = try await cache.usage()
            precondition(unknown.files == 0 && total.files == 12 && roles[category]?.files == 12)
            output[phase] = ["wall_seconds":elapsed,"unique_blobs":total.files,
                             "blob_logical":total.logical,"blob_allocated":total.allocated]
        }
        // Cold restart can use its private persisted index without re-rendering.
        let reopened = PublicPreviewCache(documents:docs,support:support)
        let begin = ProcessInfo.processInfo.systemUptime
        for i in expected.indices {
            let d = await reopened.image(category:.library,key:"fixture-\(i)") { fatalError("unexpected cold-restart render") }
            precondition(d == expected[i])
        }
        output["reopen_warm_seconds"] = ProcessInfo.processInfo.systemUptime - begin
        try await reopened.clear(.library)
        let partial = try await reopened.usage()
        precondition(partial.1.files == 12)
        try await reopened.clear(.bundled)
        let empty = try await reopened.usage()
        precondition(empty.1.files == 0)
        output["after_clearing_one_then_both_unique_blobs"] = [partial.1.files,empty.1.files]
        print(String(decoding:try JSONSerialization.data(withJSONObject:output,options:[.sortedKeys]),as:UTF8.self))
    }
}
