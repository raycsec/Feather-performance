import Foundation
import CoreFoundation

struct PublicLeaf: Sendable {
    let subject, issuer, serial, sha256: String
    let start, end: Date
}

enum ReviewVerdict: String, Sendable { case matches = "Matches inspected values", blocked = "Incompatible", unknown = "Needs verification", unsigned = "Unsigned input" }
struct ReviewCheck: Sendable, Identifiable {
    let label: String
    let verdict: ReviewVerdict
    let note: String
    let actual: String?
    /// Most unknowns are advisory (for example, offline revocation).  This flag
    /// is only for original rights that this path cannot establish or preserve.
    let requiresExternalEntitlementReview: Bool
    let requiredEvidence: Bool
    /// Only missing mandatory evidence blocks. Unknown offline trust, for example,
    /// is informational and must not be presented as the reason consent is disabled.
    var preventsSigning: Bool { verdict == .blocked || requiresExternalEntitlementReview || (requiredEvidence && verdict != .matches) }
    var id: String { label }
    init(_ label: String, _ verdict: ReviewVerdict, _ note: String, _ actual: String? = nil, requiresExternalEntitlementReview: Bool = false, requiredEvidence: Bool = false) {
        self.label=label; self.verdict=verdict; self.note=note; self.actual=actual
        self.requiresExternalEntitlementReview=requiresExternalEntitlementReview; self.requiredEvidence=requiredEvidence
    }
}
struct ReviewTarget: Sendable, Identifiable {
    let id: Int, bundleID: String?, main: Bool, checks: [ReviewCheck]
}
struct SignatureReview: Sendable, Identifiable {
    let id = UUID()
    let leaf: PublicLeaf?
    let profileName: String?, teamName: String?
    let kind: String, team: String?, grantID: String?, expiration: Date?, devices: Int?, allDevices: Bool
    var checks: [ReviewCheck]
    let profileGrants: [ReviewCheck]
    let hasReviewableIdentityAndProfile: Bool
    var canOfferMissingCredentialRecovery = false
    var targets: [ReviewTarget] = []
    var permitsConfirmation: Bool { hasReviewableIdentityAndProfile && !blocked }
    var blocked: Bool { checks.contains { $0.preventsSigning } || targets.contains { $0.checks.contains { $0.preventsSigning } } }
}
struct ReviewInputs {
    let profile: [String:Any]?
    let identity: PublicLeaf?
    let allowed: [String]?
    var envelopeSHA256: Data? = nil
    var identityProblem: SigningIdentityProblem? = nil
    var profileProblem: SigningIdentityProblem? = nil
    var hasRecoverablePrivateFile=false
    var grants: [String:Any]? { profile?["Entitlements"] as? [String:Any] }

    func summary(now: Date = Date()) -> SignatureReview {
        let end = profile?["ExpirationDate"] as? Date, start = profile?["CreationDate"] as? Date
        let all = ReviewClaims.boolean(profile?["ProvisionsAllDevices"]) == true
        let devices = (profile?["ProvisionedDevices"] as? [String]).map { Set($0).count }
        let platforms = profile?["Platform"] as? [String]
        let debug = ReviewClaims.boolean(grants?["get-task-allow"])
        var kind = "Unrecognized profile type"
        if platforms?.contains("iOS") == true {
            if all && devices == nil { kind = "In-house distribution (declared)" }
            else if !all, let devices, devices > 0, let debug { kind = debug ? "Development (declared)" : "Ad Hoc distribution (declared)" }
            else if !all, profile?["ProvisionedDevices"] == nil, debug == false { kind = "App Store distribution (inferred)" }
        }
        var checks = [ReviewCheck]()
        if let identity {
            checks.append(.init("Certificate dates", (now < identity.start || now >= identity.end) ? .blocked : .matches,
                                (now < identity.start || now >= identity.end) ? "Choose a currently valid signing certificate." : "Dates are current; trust is not established."))
        } else { let problem=identityProblem ?? .unreadableLeaf; checks.append(.init("Certificate dates", .unknown,problem.explanation,problem.safeDetail,requiredEvidence:true)) }
        if let issue=profileProblem {
            checks.append(.init("CMS profile container",.unknown,issue.explanation,issue.safeDetail,requiredEvidence:true))
        } else if profile == nil {
            checks.append(.init("CMS profile container",.unknown,"Select an intact provisioning profile from your developer account.",requiredEvidence:true))
        } else if envelopeSHA256 != nil && platforms?.contains("iOS") != true {
            // An omitted display/classification hint need not prevent archival. It is
            // not evidence that the stored profile permits signing for this platform.
            let issue=SigningIdentityProblem.profileField(.platform)
            checks.append(.init("CMS profile container",.unknown,issue.explanation,issue.safeDetail,requiredEvidence:true))
        }
        if grants == nil { checks.append(.init("Profile entitlements",.unknown,"Cannot read the entitlement dictionary. Select a current profile for this target.",requiredEvidence:true)) }
        if let end, end <= now || (start.map { $0 > now } ?? false) {
            checks.append(.init("Profile dates",.blocked,"Download a current profile from your developer account."))
        } else { checks.append(.init("Profile dates", start != nil && end != nil ? .matches : .unknown,"Dates are not a trust decision.",requiredEvidence:true)) }
        if let identity, let allowed {
            let ok = allowed.contains(identity.sha256)
            checks.append(.init("Authorized certificate",ok ? .matches : .blocked,
                                ok ? "The selected leaf is listed in the profile." : "Select a profile that lists this certificate."))
        } else { checks.append(.init("Authorized certificate",.unknown,allowed==nil ? "The profile’s certificate list is missing or unreadable. Select an intact profile." : "The selected identity must be read before its certificate can be compared with this profile.",requiredEvidence:true)) }
        checks.append(.init("Trust and revocation",.unknown,"Offline inspection does not verify Apple trust, DER policy, device eligibility or current revocation."))
        let list = (grants ?? [:]).keys.sorted().map { key in ReviewCheck(key,.unknown,ReviewClaims.explanation(key),ReviewClaims.display(grants?[key], key:key)) }
        var report=SignatureReview(leaf:identity,profileName:profile?["Name"] as? String,teamName:profile?["TeamName"] as? String,kind:kind,team:(profile?["TeamIdentifier"] as? [String])?.joined(separator:", "),
                               grantID:grants?["application-identifier"] as? String,expiration:end,devices:devices,allDevices:all,
                               checks:checks,profileGrants:list,hasReviewableIdentityAndProfile:profile != nil && grants != nil && start != nil && end != nil && identity.map { allowed?.contains($0.sha256) == true } == true)
        if identityProblem == .secretMissing,profileProblem == nil,hasRecoverablePrivateFile,let start,let end,
           now>=start,now<end,allowed != nil,grants?["application-identifier"] is String,
           (profile?["Platform"] as? [String])?.contains("iOS")==true {
            report.canOfferMissingCredentialRecovery=true
        }
        return report
    }
    func preliminary(savedFlag: Bool, storedExpired: Bool, now: Date = Date()) -> SignatureReview {
        var r = summary(now:now)
        if savedFlag || storedExpired { r.canOfferMissingCredentialRecovery=false }
        // Preserve the existing app's deny policy without relabeling an old
        // positive record as a fresh authenticated online revocation result.
        if savedFlag { r.checks.append(.init("Saved identity policy",.blocked,"This identity was previously flagged. Verify it in your developer account and select a current identity.")) }
        if storedExpired { r.checks.append(.init("Saved identity policy: dates",.blocked,"The stored identity record is expired. Reimport a current identity and profile.")) }
        if r.permitsConfirmation && ReviewedSigningMaterial(self)==nil {
            // Metadata on an informational card cannot stand in for a bound, concrete signing input.
            let badEnvelope=envelopeSHA256?.count != 32
            r.checks.append(.init(badEnvelope ? "CMS profile container" : "Selected signing certificate",.unknown,
                badEnvelope ? SigningIdentityProblem.profileUnreadable.explanation : SigningIdentityProblem.unreadableLeaf.explanation,
                requiredEvidence:true))
        }
        return r
    }
    /// Concrete old identity values can legitimately be replaced by a newly selected,
    /// separately matched identity. Missing or unreadable claims aren't such evidence.
    private func canReassignIdentity(_ key:String,old:Any?,target:String?)->Bool {
        guard let value=old as? String,let fresh=grants?[key] as? String else { return false }
        func seed(_ s:Substring)->Bool {
            !s.isEmpty && s.utf8.count<=64 && s.utf8.allSatisfy { (48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0) }
        }
        if key == "com.apple.developer.team-identifier" {
            return seed(value[...]) && seed(fresh[...]) && (profile?["TeamIdentifier"] as? [String])?.contains(fresh)==true
        }
        guard key == "application-identifier",let dot=value.firstIndex(of:"."),
              seed(value[..<dot]),ReviewClaims.validIdentifier(String(value[value.index(after:dot)...])) else { return false }
        return ReviewClaims.bundleID(target,grant:fresh,prefixes:profile?["ApplicationIdentifierPrefix"] as? [String]) == .matches
    }
    func target(_ n: Int, id: String?, evidence: ReviewTargets.Evidence) -> ReviewTarget {
        var checks = [ReviewCheck]()
        let v = ReviewClaims.bundleID(id, grant:grants?["application-identifier"] as? String, prefixes:profile?["ApplicationIdentifierPrefix"] as? [String])
        let invalidBundle = !ReviewClaims.validIdentifier(id)
        let invalidInput = "The required bundle identifier, Info.plist or executable is missing or invalid. Restore the original files."
        let note = invalidBundle ? invalidInput : v == .unknown
            ? "The profile's App ID or prefix cannot be verified. Choose a complete compatible profile."
            : v == .blocked ? "Use an App ID and profile covering this specific bundle." : "Compared against the selected profile, not another target."
        // Absence of the OLD signature is fine. Inability to establish NEW authorization is not.
        checks.append(.init("Target App ID", v == .matches ? .matches : .blocked, note))
        switch evidence {
        case let .xml(requested):
            for k in requested.keys.sorted() {
                let v = ReviewClaims.compare(k, request:requested[k], grants:grants)
                checks.append(.init(k,v,v == .blocked ? "Enable this capability for the target and regenerate its profile." : ReviewClaims.explanation(k),
                                    ReviewClaims.display(requested[k],key:k),
                                    requiresExternalEntitlementReview:v == .unknown && !canReassignIdentity(k,old:requested[k],target:id)))
            }
        case .unsigned:
            checks.append(.init("Original entitlements",.unsigned,"No original signature was found. Signing still requires a valid matching profile and certificate."))
        case .invalid:
            checks.append(.init("Original entitlements",.blocked,invalidInput))
        case .signedClaimsUnavailable:
            checks.append(.init("Original entitlements",.unknown,"This signature format or architecture does not expose readable original entitlements. No capability is assumed.",requiresExternalEntitlementReview:true))
        }
        return .init(id:n,bundleID:id,main:n==0,checks:checks)
    }
}

enum ReviewClaims {
    static let descriptions: [String:String] = [
        "application-identifier":"App identity is derived from the selected profile and target bundle ID.",
        "com.apple.developer.team-identifier":"The signing team is derived from the new identity.",
        "keychain-access-groups":"Shares Keychain items between authorized apps.",
        "com.apple.security.application-groups":"Shares an app-group container with approved targets.",
        "aps-environment":"Selects the development or production push-notification environment.",
        "com.apple.developer.associated-domains":"Associates the app with approved web domains.",
        "com.apple.developer.icloud-container-identifiers":"Authorizes specific iCloud containers.",
        "com.apple.developer.icloud-services":"Authorizes declared iCloud services.",
        "com.apple.developer.ubiquity-kvstore-identifier":"Authorizes the named iCloud key-value store.",
        "com.apple.developer.applesignin":"Allows the app to offer Sign in with Apple.",
        "com.apple.developer.in-app-payments":"Authorizes the listed Apple Pay merchant identifiers.",
        "com.apple.developer.healthkit":"Allows the app to request access to HealthKit; user consent is separate.",
        "get-task-allow":"Allows an authorized debugger to attach.",
        "com.apple.developer.kernel.increased-memory-limit":"Requests a larger memory limit on supported devices.",
        "com.apple.developer.kernel.extended-virtual-addressing":"Requests additional virtual address space on supported devices."
    ]
    static func explanation(_ k: String) -> String { descriptions[k] ?? "Unrecognized entitlement; check Apple's documentation." }
    static func boolean(_ v: Any?) -> Bool? {
        guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }; return n.boolValue
    }
    static func display(_ v: Any?, key: String) -> String? {
        if let b = boolean(v) { return b ? "true" : "false" }
        guard descriptions[key] != nil else { return nil } // Arbitrary custom strings may contain private data.
        if let s = v as? String { return String(s.prefix(1024)) }
        if let a = v as? [String], a.count <= 128 { return a.map { String($0.prefix(256)) }.joined(separator:"\n") }
        return nil
    }
    // Validate known authorization-bearing types without converting arrays/strings/bools
    // into each other. Unknown plist values are preserved, never promoted into new rights.
    static func invalidProvisionField(_ p:[String:Any],parsedMembers:[String]?) -> ProvisionField? {
        func seeds(_ name:String)->[String]? {
            guard let a=p[name] as? [String],!a.isEmpty,a.count<=128,a.allSatisfy({!$0.isEmpty && $0.utf8.count<=64 &&
                $0.utf8.allSatisfy({(65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)})}) else{return nil}
            return a
        }
        guard let start=p["CreationDate"] as? Date else{return .creation}
        guard let end=p["ExpirationDate"] as? Date,end>start else{return .expiration}
        guard let teams=seeds("TeamIdentifier") else{return .team}
        guard let prefixes=seeds("ApplicationIdentifierPrefix") else{return .prefixes}
        guard let grants=p["Entitlements"] as? [String:Any] else{return .grants}
        guard let app=grants["application-identifier"] as? String,app.utf8.count<=512,
              let dot=app.firstIndex(of:"."),prefixes.contains(String(app[..<dot])) else{return .appID}
        var rule=String(app[app.index(after:dot)...])
        if rule != "*" {
            if rule.hasSuffix("*"){rule.removeLast();if rule.hasSuffix("."){rule.removeLast()}}
            if !validIdentifier(rule){return .appID}
        }
        if let raw=grants["com.apple.developer.team-identifier"] {
            guard let team=raw as? String,teams.contains(team) else{return .teamGrant}
        }
        if parsedMembers?.isEmpty != false {return .certificates}
        if let raw=p["Platform"] {
            guard let a=raw as? [String],!a.isEmpty,a.allSatisfy({!$0.isEmpty}) else{return .platform}
        }
        if let raw=p["PPQCheck"],boolean(raw)==nil{return .ppq}
        if let raw=p["ProvisionsAllDevices"],boolean(raw)==nil{return .allDevices}
        if let raw=p["ProvisionedDevices"],!(raw is [String]){return .devices}
        if let raw=p["DER-Encoded-Profile"],(raw as? Data)?.isEmpty != false{return .der}
        if let raw=grants["get-task-allow"],boolean(raw)==nil{return .debug}
        if let raw=grants["keychain-access-groups"],!(raw is [String]){return .keychain}
        return nil
    }
    static func pattern(_ expected: String, _ candidate: String, allowStar: Bool) -> ReviewVerdict {
        guard !expected.isEmpty, !candidate.isEmpty, !candidate.contains("*"), !candidate.contains("$("), !expected.contains("$(") else { return .unknown }
        if expected == candidate { return .matches }
        if !expected.contains("*") { return .blocked }
        guard allowStar, expected == "*" || expected.hasSuffix(".*"), expected.filter({ $0 == "*" }).count == 1 else { return .unknown }
        return candidate.hasPrefix(expected.dropLast()) ? .matches : .blocked
    }
    /// Bundle IDs are data, not glob expressions or regular expressions. Never fold case,
    /// accept a trailing newline, or substitute the Team ID for a legacy App ID prefix.
    static func validIdentifier(_ value: String?) -> Bool {
        guard let s = value, !s.isEmpty, s.utf8.count <= 255 else { return false }
        var needComponent = true
        for c in s.utf8 {
            if c == 46 { guard !needComponent else { return false }; needComponent = true; continue }
            guard (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || c == 45 else { return false }
            needComponent = false
        }
        return !needComponent
    }
    /// Rewrite only a concrete app identity and its dot-delimited descendants.
    /// Profiles, keychain groups and app group containers are never retargeted here.
    static func mappedBundleID(_ identifier: String, from original: String, to replacement: String) -> String {
        guard validIdentifier(identifier), validIdentifier(original), validIdentifier(replacement),
              original != replacement else { return identifier }
        if identifier == original { return replacement }
        guard identifier.utf8.starts(with:(original + ".").utf8) else { return identifier }
        return replacement + identifier.dropFirst(original.count)
    }

    static func remapNestedPlist(_ originalPlist:[String:Any], from original:String, to replacement:String) -> [String:Any]? {
        var plist = originalPlist, changed = false
        for key in ["CFBundleIdentifier","WKCompanionAppBundleIdentifier"] {
            if let id = plist[key] as? String {
                let mapped = mappedBundleID(id,from:original,to:replacement)
                if mapped != id { plist[key] = mapped; changed = true }
            }
        }
        if var ext = plist["NSExtension"] as? [String:Any],
           var attrs = ext["NSExtensionAttributes"] as? [String:Any], let id = attrs["WKAppBundleIdentifier"] as? String {
            let mapped = mappedBundleID(id,from:original,to:replacement)
            if mapped != id {
                attrs["WKAppBundleIdentifier"] = mapped; ext["NSExtensionAttributes"] = attrs
                plist["NSExtension"] = ext; changed = true
            }
        }
        return changed ? plist : nil
    }
    /// The caller supplies only the leased private staging path, never the external source.
    /// An unchanged plist is left byte-for-byte untouched. Preserve the serialization
    /// format when rewriting, and propagate write errors rather than reviewing the wrong ID.
    @discardableResult
    static func updateNestedPlist(at url:URL, from original:String, to replacement:String) throws->Bool {
        guard let data=PublicSigningInputs.boundedFile(url,max:4<<20) else { throw CocoaError(.fileReadCorruptFile) }
        var format=PropertyListSerialization.PropertyListFormat.binary
        guard let plist=try PropertyListSerialization.propertyList(from:data,options:[],format:&format) as? [String:Any]
            else { throw CocoaError(.fileReadCorruptFile) }
        guard let modified=remapNestedPlist(plist,from:original,to:replacement) else { return false }
        let encoded=try PropertyListSerialization.data(fromPropertyList:modified,format:format,options:0)
        try encoded.write(to:url,options:.atomic);return true
    }

    static func bundleID(_ id: String?, grant: String?, prefixes: [String]?) -> ReviewVerdict {
        guard let id, validIdentifier(id), let grant, grant.utf8.count <= 512,
              let dot = grant.firstIndex(of:"."), let prefixes, !prefixes.isEmpty else { return .unknown }
        let prefix = String(grant[..<dot])
        guard !prefix.isEmpty, prefix.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) }),
              prefixes.contains(prefix) else { return .unknown }
        let rule = String(grant[grant.index(after:dot)...])
        if rule == "*" { return .matches }
        if rule.hasSuffix("*") {
            // Apple App ID matching: the single final star consumes at least one
            // character; all preceding characters must match literally.
            let literal = rule.dropLast()
            let base = literal.last == "." ? String(literal.dropLast()) : String(literal)
            guard validIdentifier(base) else { return .unknown }
            return id.utf8.count > literal.utf8.count && id.utf8.starts(with:literal.utf8) ? .matches : .blocked
        }
        guard validIdentifier(rule) else { return .unknown }
        return rule == id ? .matches : .blocked
    }
    static func compare(_ key: String, request: Any?, grants: [String:Any]?) -> ReviewVerdict {
        guard descriptions[key] != nil, let grants else { return .unknown }
        if key == "application-identifier" || key == "com.apple.developer.team-identifier" {
            // Resigning may reassign these identifiers. A difference in the *old*
            // signature alone is not grounds to reject the new target identity.
            guard let original=request as? String, let allowed=grants[key] as? String else { return .unknown }
            return pattern(allowed,original,allowStar:key=="application-identifier") == .matches ? .matches : .unknown
        }
        let allowStar = ["keychain-access-groups","com.apple.developer.ubiquity-kvstore-identifier",
                         "com.apple.developer.associated-domains","com.apple.developer.icloud-container-identifiers"].contains(key)
        if let b = boolean(request) {
            guard ["get-task-allow","com.apple.developer.healthkit","com.apple.developer.kernel.increased-memory-limit","com.apple.developer.kernel.extended-virtual-addressing"].contains(key) else { return .unknown }
            if !b { return .matches } // false isn't a request for the capability
            guard let grant = grants[key] else { return .blocked }
            return boolean(grant).map { $0 ? .matches : .blocked } ?? .unknown
        }
        let strings = ["aps-environment","com.apple.developer.ubiquity-kvstore-identifier"]
        let arrays = ["com.apple.developer.applesignin","com.apple.developer.in-app-payments","keychain-access-groups","com.apple.security.application-groups","com.apple.developer.associated-domains",
                      "com.apple.developer.icloud-container-identifiers","com.apple.developer.icloud-services"]
        let values: [String]
        if strings.contains(key), let r = request as? String { values = [r] }
        else if arrays.contains(key), let a = request as? [String] { values = a }
        else { return .unknown }
        guard !values.isEmpty else { return .matches }
        guard let grant = grants[key] else { return .blocked }
        let options: [String]
        if let s = grant as? String, strings.contains(key) || (allowStar && s == "*") { options = [s] }
        else if let a = grant as? [String], arrays.contains(key) { options = a }
        else { return .unknown }
        var unknown = false
        for v in values {
            let rs = options.map { pattern($0,v,allowStar: allowStar) }
            if rs.contains(.matches) { continue }
            if rs.contains(.unknown) { unknown = true } else { return .blocked }
        }
        return unknown ? .unknown : .matches
    }
}
