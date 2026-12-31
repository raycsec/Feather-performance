// Only explicit user imports reach this batch. No default URL list or automatic fetch.
import Foundation

struct SourceBatchResult<Value: Sendable>: Sendable {
    let ordered: [(url: URL, value: Value)]
    let rejectedCount: Int
}
private struct SourceBatchRow<Value: Sendable>: Sendable {
    let slot: Int
    let value: Value?
}
enum SourceBatch {
    static func load<Value: Sendable>(
        _ urls: [URL], maxConcurrent: Int = 4,
        fetch: @escaping @Sendable (URL) async throws -> Value
    ) async throws -> SourceBatchResult<Value> {
        var seen = Set<URL>()
        let inputs = urls.filter { seen.insert($0).inserted }
        try Task.checkCancellation()
        var results = [Value?](repeating: nil, count: inputs.count)
        try await withThrowingTaskGroup(of: SourceBatchRow<Value>.self) { group in
            var next = 0
            let perform: @Sendable (Int) async throws -> SourceBatchRow<Value> = { i in
                try Task.checkCancellation()
                do {
                    let value = try await fetch(inputs[i])
                    try Task.checkCancellation()
                    return .init(slot: i, value: value)
                } catch {
                    try Task.checkCancellation()
                    return .init(slot: i, value: nil)
                }
            }
            for _ in 0..<min(inputs.count, max(1, min(4, maxConcurrent))) {
                let i = next; next += 1
                group.addTask { try await perform(i) }
            }
            while let row = try await group.next() {
                try Task.checkCancellation()
                results[row.slot] = row.value
                if next < inputs.count {
                    let i = next; next += 1
                    group.addTask { try await perform(i) }
                }
            }
        }
        try Task.checkCancellation()
        let ordered = inputs.indices.compactMap { i in results[i].map { (url: inputs[i], value: $0) } }
        return .init(ordered: ordered, rejectedCount: inputs.count - ordered.count)
    }
}
