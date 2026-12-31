// Read-only observation of the production review entry point. No signing, keychain or device access.
import Foundation

@main struct Witness {
    static func main() throws {
        let app = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let ids = ["com.raysec.feather", "com.raysec.feather.activity"]
        let prefix = "SAMPLE0001", now = Date(), day: TimeInterval = 86400
        // Deliberately fabricated public metadata, NOT the owner's identity, a real
        // certificate, or an authenticated CMS document. Same display name for all cases.
        let leaf = PublicLeaf(subject:"fixture", issuer:"fixture", serial:"00", sha256:"fixture-only",
                              start:now.addingTimeInterval(-day),end:now.addingTimeInterval(day))
        let cases: [(String, String, [Bool])] = [
            ("global wildcard", "*", [true,true]), ("scoped wildcard", "com.raysec.*", [true,true]),
            ("exact host", ids[0], [true,false]), ("exact extension", ids[1], [false,true]),
            ("different namespace", "org.example.*", [false,false])]
        var observed = [[String:Any]]()
        for (tag,pattern,expected) in cases {
            let profile: [String:Any] = ["Name":"Illustrative Wildcard","TeamIdentifier":["TEAM000001"],
                "ApplicationIdentifierPrefix":[prefix],"ExpirationDate":now.addingTimeInterval(day),
                "CreationDate":now.addingTimeInterval(-day),"Entitlements":["application-identifier":prefix+"."+pattern]]
            func observe(_ id: PublicLeaf?) throws -> SignatureReview {
                let inputs = ReviewInputs(profile:profile,identity:id,allowed:["fixture-only"])
                return try ReviewTargets.review(app:app,inputs:inputs,cancelled:{false})
            }
            let r = try observe(leaf)
            precondition(r.targets.count == 2 && Set(r.targets.compactMap(\.bundleID)) == Set(ids))
            for (i,bundleID) in ids.enumerated() {
                guard let target = r.targets.first(where:{$0.bundleID==bundleID}),
                      let appID = target.checks.first(where:{$0.label=="Target App ID"}) else {
                    preconditionFailure("Missing target or App ID observation")
                }
                precondition(appID.verdict == (expected[i] ? .matches : .blocked))
                // This witness uses the real unmodified executable and plist from the
                // verified release, not just the extension or an inferred absence.
                let original = target.checks.filter { $0.label == "Original entitlements" }
                precondition(original.count == 1 && original[0].verdict == .unsigned)
                precondition(r.grantID == prefix + "." + pattern)
                observed.append(["case":tag,"bundle":bundleID,"authorizedAppID":r.grantID ?? "",
                                 "appID":appID.verdict.rawValue,"original":original[0].verdict.rawValue])
            }
            precondition(r.permitsConfirmation == expected.allSatisfy{$0})
            let noIdentity = try observe(nil)
            precondition(!noIdentity.permitsConfirmation)
        }
        let data = try JSONSerialization.data(withJSONObject:observed,options:[.prettyPrinted,.sortedKeys])
        print(String(decoding:data,as:UTF8.self))
    }
}
