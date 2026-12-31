// Uses only the locally generated test app and deliberately illustrative public metadata.
// No signing credentials, user files, Keychain, network, profile construction or signing.
import Foundation
@main struct CompatibilityReview {
    static func main() throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let meta = try PropertyListSerialization.propertyList(from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])), options:[],format:nil) as! [String:Any]
        let now=Date()
        let leaf=PublicLeaf(subject:"test",issuer:"test",serial:"00",sha256:"no-certificate",
                            start:now.addingTimeInterval(-3600),end:now.addingTimeInterval(3600))
        func scan(_ leaf:PublicLeaf?) throws -> SignatureReview {
            try ReviewTargets.review(app:root,inputs:ReviewInputs(profile:meta,identity:leaf,allowed:["no-certificate"]),cancelled:{false})
        }
        let r=try scan(leaf), without=try scan(nil)
        let targets=r.targets.map { t -> [String:Any] in
            ["id":t.bundleID ?? "", "main":t.main,
             "idStatus":t.checks.first(where:{$0.label=="Target App ID"})?.verdict.rawValue ?? "",
             "original":t.checks.first(where:{$0.label=="Original entitlements"})?.verdict.rawValue ?? ""]
        }.sorted { ($0["id"] as! String) < ($1["id"] as! String) }
        let value:[String:Any]=["permitsPreparation":r.permitsConfirmation,"permitsWithNoIdentity":without.permitsConfirmation,"targets":targets]
        print(String(decoding:try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]),as:UTF8.self))
    }
}
