// Compare genuine Apple-built samples on Darwin, or existing distinctly labelled
// local controls. Inspect only. No test entry point invokes Feather's signer.
import Foundation

@main struct Probe {
    enum Specimen: String { case phone = "phone", unsignedUniversal, signedUniversal }
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4, ["apple-tools","non-apple-controls"].contains(args[3]) else {
            throw NSError(domain:"Usage",code:1)
        }
        let dir = URL(fileURLWithPath:args[1],isDirectory:true)
        let input = PublicSigningInputs.inspect(dir.appendingPathComponent("all.mobileprovision"),
                                                key:dir.appendingPathComponent("local.p12"),password:"")
        let specimen = dir.appendingPathComponent("p7-samples",isDirectory:true)
        let cases: [(Specimen,Specimen)] = [(.phone,.phone),(.unsignedUniversal,.phone),
                                             (.phone,.unsignedUniversal),(.phone,.signedUniversal),
                                             (.signedUniversal,.phone)]
        var outcomes = [[String:Any]]()
        for (i,pair) in cases.enumerated() {
            let folder = dir.appendingPathComponent("Sample\(i).app",isDirectory:true)
            let ext = folder.appendingPathComponent("PlugIns/Feature.appex",isDirectory:true)
            let ids = ["com.raysec.feather","com.raysec.feather.activity"]
            for (j,target) in [folder,ext].enumerated() {
                let x = j == 0 ? pair.0 : pair.1
                try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
                try FileManager.default.copyItem(at:specimen.appendingPathComponent(x.rawValue),
                                                  to:target.appendingPathComponent("Fixture"))
                var info: [String:Any] = ["CFBundleIdentifier":ids[j],"CFBundleExecutable":"Fixture",
                                         "CFBundleVersion":"1","CFBundlePackageType": j == 0 ? "APPL":"XPC!"]
                if j == 1 { info["NSExtension"]=["NSExtensionPointIdentifier":"com.apple.widgetkit-extension"] }
                let bytes = try PropertyListSerialization.data(fromPropertyList:info,format:.binary,options:0)
                try bytes.write(to:target.appendingPathComponent("Info.plist"),options:.withoutOverwriting)
            }
            let report = try ReviewTargets.review(app:folder,inputs:input,cancelled:{false})
            precondition(report.targets.count == 2 && Set(report.targets.compactMap(\.bundleID)) == Set(ids))
            let expected = pair.0 != .signedUniversal && pair.1 != .signedUniversal
            guard let authorized = report.checks.first(where:{$0.label=="Authorized certificate"}) else {
                preconditionFailure("No synthetic profile membership result")
            }
            precondition(authorized.verdict == .matches && report.hasReviewableIdentityAndProfile)
            for (j,id) in ids.enumerated() {
                let x = j == 0 ? pair.0 : pair.1
                guard let target=report.targets.first(where:{$0.bundleID==id}), let original=target.checks.first(where:{$0.label=="Original entitlements"}) else {
                    preconditionFailure("Missing required target observation")
                }
                precondition(target.checks.first(where:{$0.label=="Target App ID"})?.verdict == .matches)
                precondition(original.verdict == (x == .signedUniversal ? .unknown:.unsigned))
                precondition(original.requiresExternalEntitlementReview == (x == .signedUniversal))
            }
            precondition(report.permitsConfirmation == expected)
            // Exercise the final per-sheet consumer, not just an enum or disabled button.
            for accept in [false,true] {
                let gate=SigningConsent(); var deliveries=0
                let decided = await gate.ask(report,cancelled:{false},publish:{ shown in
                    if let shown { deliveries += 1; precondition(shown.id==report.id); gate.decide(accept) }
                })
                precondition(deliveries == 1 && decided == (expected && accept))
            }
            outcomes.append(["host":pair.0.rawValue,"extension":pair.1.rawValue,
                             "appIDsMatched":true,"positiveDecisionAdmitted":expected,"negativeDecisionAdmitted":false])
        }
        let report:[String:Any]=["fixtureProducer":args[3],"cases":outcomes,"usedOwnerIdentity":false,
                                 "rewroteAnyFixtureSignatureDuringReview":false,
                                 "realAppleDeveloperAuthorizationVerified":false,"iOSInstallVerified":false]
        let bytes=try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys])
        try bytes.write(to:URL(fileURLWithPath:args[2]),options:.withoutOverwriting)
    }
}
