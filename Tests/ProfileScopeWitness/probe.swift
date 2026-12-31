// Observes the real P8 parser and the model consumed by SignatureReviewSections.
// Only the caller's disposable test files are accepted. Never calls any signing or installation operation.
import Foundation

enum Failed: Error { case observation(String) }
func need(_ yes: Bool,_ why:String) throws {if !yes {throw Failed.observation(why)}}
@main struct Witness {
    static func main() throws {
        let t=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let publicLeaf=try String(contentsOf:t.appendingPathComponent("expected-leaf.txt"),encoding:.utf8)
        let host="org.example.testspace.host", widget=host+".widget", seed="TSTSEED001", team="TSTTEAM001"
        let high:[String:Any]=["com.apple.developer.kernel.increased-memory-limit":true,
                                "com.apple.developer.kernel.extended-virtual-addressing":true,
                                "com.apple.security.application-groups":["group.org.example.fixture"],
                                "aps-environment":"development"]
        let expectedRows = [
            "com.apple.developer.kernel.increased-memory-limit":("Requests a larger memory limit on supported devices.","true"),
            "com.apple.developer.kernel.extended-virtual-addressing":("Requests additional virtual address space on supported devices.","true"),
            "com.apple.security.application-groups":("Shares an app-group container with approved targets.","group.org.example.fixture"),
            "aps-environment":("Selects the development or production push-notification environment.","development")]
        let common:Set<String>=["application-identifier","com.apple.developer.team-identifier","keychain-access-groups","get-task-allow"]
        var rows=[[String:Any]]();var signedContainers=[Data]()
        for exact in [true,false] {
            let tag=exact ? "A":"B",scope=seed+"."+(exact ? "org.example.other.only":"org.example.testspace.*")
            let profile=t.appendingPathComponent(tag+".mobileprovision")
            let data=PublicSigningInputs.inspect(profile,key:t.appendingPathComponent("selected.p12"), password:"")
            let noLeaf=PublicSigningInputs.inspect(profile,key:nil,password:nil)
            let unlisted=PublicSigningInputs.inspect(profile,key:t.appendingPathComponent("issuer.p12"),password:"")
            let report=try ReviewTargets.review(app:t.appendingPathComponent("Own.app"),inputs:data,cancelled:{false})
            let choose=report.checks.first { $0.label=="Authorized certificate" }
            try need(report.leaf?.sha256==publicLeaf && data.allowed==[publicLeaf] && choose?.verdict == .matches,"selected PKCS12 leaf vs embedded developer list")
            try need(noLeaf.summary().checks.first{$0.label=="Authorized certificate"}?.verdict == .unknown && !noLeaf.summary().permitsConfirmation,"missing leaf never proves membership")
            let other=unlisted.summary()
            try need(other.leaf?.sha256 != nil && other.leaf?.sha256 != publicLeaf && other.checks.first{$0.label=="Authorized certificate"}?.verdict == .blocked && !other.permitsConfirmation,"envelope certificate is not the selected developer leaf")
            guard let stamp=data.envelopeSHA256 else {throw Failed.observation("no envelope digest")};signedContainers.append(stamp)
            try need(report.grantID==scope && report.team==team && report.profileName=="Same synthetic name" && report.teamName=="Fixture team"
                      && report.devices==3 && !report.allDevices && report.kind=="Ad Hoc distribution (declared)","profile summary")
            try need(report.hasReviewableIdentityAndProfile && report.permitsConfirmation == !exact,"selected profile and preparation eligibility")
            try need(report.checks.first{$0.label=="Trust and revocation"}?.verdict == .unknown,"no trust inference")
            let got=Set(report.profileGrants.map(\.label))
            try need(got==(exact ? common.union(Set(high.keys)):common),"unexpected profile entitlement rows")
            var declared=[[String:Any]]();var explicit=[[String:String]]()
            for key in high.keys.sorted() {
                let display=report.profileGrants.first{$0.label==key}
                if exact {
                    guard let item=display, let (note,value)=expectedRows[key] else {throw Failed.observation("display row missing")}
                    try need(item.verdict == .unknown && item.note==note && item.actual==value,"displayed entitlement name/description/value")
                    declared.append(["key":key,"declaredInProfile":true,"displayNote":item.note,"displayValue":value])
                }else{
                    try need(display==nil,"wildcard must not fabricate a permission")
                    declared.append(["key":key,"declaredInProfile":false])
                }
                // Independent question about an *explicit hypothetical* request. Never inserts claims in a binary.
                let verdict=ReviewClaims.compare(key, request:high[key],grants:data.grants)
                try need(verdict == (exact ? .matches:.blocked),"requested entitlement vs selected profile")
                explicit.append(["key":key,"reviewVerdict":verdict.rawValue])
            }
            var targets=[[String:Any]]();try need(report.targets.count==2,"target count")
            for id in [host,widget] {
                guard let row=report.targets.first(where:{$0.bundleID==id}), let appID=row.checks.first(where:{$0.label=="Target App ID"}),
                      let orig=row.checks.first(where:{$0.label=="Original entitlements"}) else {throw Failed.observation("target row missing")}
                try need(appID.verdict == (exact ? .blocked:.matches) && orig.verdict == .unsigned && row.main == (id==host),"target wrong")
                try need(!row.checks.contains { high.keys.contains($0.label) },"unsigned source should not inherit profile grants")
                targets.append(["id":id,"role":row.main ? "host":"widget","targetScopeVerdict":appID.verdict.rawValue,"originalEvidence":orig.verdict.rawValue])
            }
            rows.append(["profile":tag,"selectedLeafMatchesDeveloperList":true,"envelopeIssuerSelectedInstead":"Incompatible",
                         "missingLeafMembership":"Needs verification","team":team,"declaredDeviceCount":3,"type":report.kind,
                         "scope":scope,"keysVisibleInProfileDisclosure":got.sorted(),"advancedGrants":declared,
                         "explicitHypotheticalRequestComparisons":explicit,"targets":targets,"permitsConfirmationOfPreparation":report.permitsConfirmation,
                         "trustAndRevocation":"Needs verification"])
        }
        try need(signedContainers.count==2 && signedContainers[0] != signedContainers[1],"two distinct envelopes required")
        let out:[String:Any]=["source":CommandLine.arguments[2],"sameGeneratedSelectedLeafBoth":true,
                "differentSyntheticEnvelopes":true,"sameProfileDisplayNameBoth":true,"sameFakeDeviceListBoth":true,
                "profiles":rows,"testedRealP8ReviewModel":true,"ownerCredentialsRead":false,
                "signedApplication":false,"installedOrLaunched":false,"appleTrustVerified":false,"visualDeviceUIObserved":false]
        print(String(decoding:try JSONSerialization.data(withJSONObject:out,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
    }
}
