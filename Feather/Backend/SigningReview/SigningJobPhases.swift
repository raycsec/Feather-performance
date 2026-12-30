import Foundation

/// Run only preparation and actual signing/publication under admission. The handler's
/// private directory lease lives across the separate, slot-free human-review phase.
enum SigningJobPhases {
    enum Lane { case prepare, sign }
    static func run<P>(acquire: (Lane) async throws -> Void, release: () async -> Void,
                       prepare: () async throws -> P, consent: (P) async throws -> Void,
                       sign: (P) async throws -> Void) async throws {
        func admitted<T>(_ lane:Lane, _ body: () async throws -> T) async throws -> T {
            try await acquire(lane)
            do {
                let result = try await body()
                await release()
                return result
            } catch { await release(); throw error }
        }
        let prepared = try await admitted(.prepare,prepare)
        try await consent(prepared)
        try await admitted(.sign) { try await sign(prepared) }
    }
}

struct ReviewedSigningMaterial: Equatable, Sendable {
    let leaf, profile: Data
    init?(_ inputs: ReviewInputs) {
        guard let text=inputs.identity?.sha256, text.utf8.count==64,
              let envelope=inputs.envelopeSHA256,envelope.count==32 else { return nil }
        let hex=Array(text.utf8)
        func digit(_ c:UInt8)->UInt8? {
            if (48...57).contains(c) { return c-48 }
            if (65...70).contains(c) { return c-55 }
            return nil
        }
        var result=Data()
        for i in stride(from:0,to:64,by:2) {
            guard let a=digit(hex[i]),let b=digit(hex[i+1]) else { return nil }
            result.append((a<<4)|b)
        }
        leaf=result; profile=envelope
    }
}
struct PreparedSignatureReview {
    let report: SignatureReview
    let binding: ReviewedSigningMaterial?
    var ready: Bool { report.permitsConfirmation && binding != nil }
}
