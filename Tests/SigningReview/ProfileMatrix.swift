import Foundation

/// Fictitious CMS profiles and scratch Mach-O specimens. Never accesses a device keychain or calls a signer.
@MainActor func runProfileMatrix(_ t: URL,
    consent: @MainActor (SignatureReview, SignatureReview) async -> Void) async throws {
    let root=t.appendingPathComponent("Unsigned.app"), plugin=root.appendingPathComponent("PlugIns/Live.appex")
    func scan(_ name:String,_ app:URL?=nil) throws->SignatureReview {
        let inputs=PublicSigningInputs.inspect(t.appendingPathComponent(name+".mobileprovision"),key:t.appendingPathComponent("local.p12"),password:"")
        precondition(inputs.profile?["Name"] as? String == "Fixture named Wildcard")
        return try ReviewTargets.review(app:app ?? root,inputs:inputs,cancelled:{false})
    }
    reviewTrace("profile-coverage")
    let global=try scan("all"), specific=try scan("main-only")
    for (name,host,child) in [("all",true,true),("scoped",true,true),("main-only",true,false),
                              ("scoped-other",false,false),("bad-prefix",false,false),("bad-pattern",false,false)] {
        let r=try scan(name)
        precondition(r.targets.count==2 && r.targets[0].bundleID=="com.raysec.feather" && r.targets[1].bundleID=="com.raysec.feather.activity")
        for (target,ok) in zip(r.targets,[host,child]) {
            precondition(target.checks.first{ $0.label=="Target App ID" }?.verdict == (ok ? .matches : .blocked))
            precondition(target.checks.first{ $0.label=="Original entitlements" }?.verdict == .unsigned)
        }
        precondition(r.permitsConfirmation == (host && child))
    }
    // Positive and true mismatched reports through the actual per-sheet consent controller.
    await consent(global,specific)
    let prefix=["PREFIX1234"]
    precondition(ReviewClaims.bundleID("com.raysec2.x",grant:"PREFIX1234.com.raysec.*",prefixes:prefix) == .blocked)
    precondition(ReviewClaims.bundleID("com.raysec",grant:"PREFIX1234.com.raysec.*",prefixes:prefix) == .blocked)
    precondition(ReviewClaims.bundleID("com.raysec\n",grant:"PREFIX1234.*",prefixes:prefix) == .unknown)
    for s in ["","com..app",".app","x.", "com.a/b", "com.*", "com.ß", String(repeating:"a",count:256)] { precondition(!ReviewClaims.validIdentifier(s)) }
    precondition(ReviewClaims.bundleID("com.raysec.feather",grant:"PREFIX1234.com.raysec.fea*",prefixes:prefix) == .matches)
    precondition(ReviewClaims.bundleID("com.raysec.fea",grant:"PREFIX1234.com.raysec.fea*",prefixes:prefix) == .blocked)
    precondition(ReviewClaims.bundleID("com.raysec.feather",grant:"PREFIX1234.com.raysec.f*e*",prefixes:prefix) == .unknown)
    precondition(ReviewClaims.bundleID("com.example",grant:"PREFIX1234.*",prefixes:nil) == .unknown)
    let m=ReviewClaims.mappedBundleID
    precondition(m("com.one.host","com.one.host","com.two.app")=="com.two.app")
    precondition(m("com.one.host.ext","com.one.host","com.two.app")=="com.two.app.ext")
    precondition(m("com.one.hosting.ext","com.one.host","com.two.app")=="com.one.hosting.ext")
    precondition(m("org.sibling.com.one.host.ext","com.one.host","com.two.app")=="org.sibling.com.one.host.ext")
    let group="group.com.one.host"
    let original:[String:Any]=["CFBundleIdentifier":"com.one.host.widget","WKCompanionAppBundleIdentifier":"com.one.host",
        "NSExtension":["NSExtensionFileProviderDocumentGroup":group,"NSExtensionAttributes":["WKAppBundleIdentifier":"com.one.host.watch"]]]
    let mapped=ReviewClaims.remapNestedPlist(original,from:"com.one.host",to:"com.two.app")!
    let ext=mapped["NSExtension"] as! [String:Any]
    precondition(mapped["CFBundleIdentifier"] as? String=="com.two.app.widget" && mapped["WKCompanionAppBundleIdentifier"] as? String=="com.two.app")
    precondition((ext["NSExtensionAttributes"] as? [String:Any])?["WKAppBundleIdentifier"] as? String=="com.two.app.watch")
    precondition(ext["NSExtensionFileProviderDocumentGroup"] as? String==group)
    precondition(ReviewClaims.remapNestedPlist(mapped,from:"com.one.host",to:"com.two.app")==nil)
    for format in [PropertyListSerialization.PropertyListFormat.xml,.binary] {
        let destination=t.appendingPathComponent("map-\(format.rawValue).plist")
        let stage=format == .xml ? "xml-plist" : "binary-plist"
        reviewTrace(stage+":encode")
        let before=try PropertyListSerialization.data(fromPropertyList:original,format:format,options:0)
        try before.write(to:destination)
        reviewTrace(stage+":first-remap")
        let changed=try ReviewClaims.updateNestedPlist(at:destination,from:"com.one.host",to:"com.two.app")
        reviewTrace(stage+":parse-published-result")
        let after=try Data(contentsOf:destination);var stored=PropertyListSerialization.PropertyListFormat.openStep
        let reread=try PropertyListSerialization.propertyList(from:after,options:[],format:&stored) as! [String:Any]
        precondition(changed && stored==format && reread["CFBundleIdentifier"] as? String=="com.two.app.widget")
        let stageExt=reread["NSExtension"] as! [String:Any];precondition(stageExt["NSExtensionFileProviderDocumentGroup"] as? String==group)
        reviewTrace(stage+":same-url-no-op-remap")
        let again=try ReviewClaims.updateNestedPlist(at:destination,from:"com.one.host",to:"com.two.app")
        let unchanged=try Data(contentsOf:destination);precondition(!again && unchanged==after)
    }
    reviewTrace("linked-executable")
    let exe=plugin.appendingPathComponent("Own")
    if FileManager.default.fileExists(atPath:t.appendingPathComponent("Linked").path) {
        try Data(contentsOf:t.appendingPathComponent("Linked")).write(to:exe)
        let linked = try scan("all")
        precondition(linked.permitsConfirmation && linked.targets[1].checks.contains { $0.verdict == .unsigned })
        print("PASS: independent compiler/linker-generated arm64 iOS executable has no original signature and remains eligible for review")
    }
    reviewTrace("opaque-and-missing-executables")
    for (name,expected) in [("multi",ReviewVerdict.unsigned),("no-xml",.unknown),("broken-index",.blocked)] {
        try Data(contentsOf:t.appendingPathComponent(name)).write(to:exe)
        let inspected=try scan("all")
        precondition(inspected.targets[1].checks.first { $0.label=="Original entitlements" }?.verdict == expected)
    }
    let opaqueRoot=t.appendingPathComponent("Opaque.app")
    let unknownClaim=try scan("minimum",opaqueRoot)
    precondition(!unknownClaim.permitsConfirmation)
    precondition(unknownClaim.targets[0].checks.contains { $0.label=="org.example.unrecognized-feature" && $0.requiresExternalEntitlementReview && $0.verdict == .unknown })
    for (name,pass) in [("no-xml",false),("all-unsigned",true),("opaque-first",false),("opaque-last",false)] {
        try Data(contentsOf:t.appendingPathComponent(name)).write(to:opaqueRoot.appendingPathComponent("Shape"))
        let result=try scan("minimum",opaqueRoot)
        precondition(result.targets.count==1 && result.targets[0].checks.contains { $0.label=="Target App ID" && $0.verdict == .matches })
        precondition(result.permitsConfirmation==pass && result.blocked == !pass)
        let original=result.targets[0].checks.first { $0.label=="Original entitlements" }!
        precondition(original.verdict == (pass ? .unsigned : .unknown) && original.requiresExternalEntitlementReview == !pass)
        if !pass { await consent(global,result) }
    }
    print("PASS: same explicit profile/single ID; unknown original claims cannot be approved, all-unsigned slices remain eligible, mixed signed slices refused in either order")
    try FileManager.default.removeItem(at:exe)
    let missing=try scan("all");precondition(!missing.permitsConfirmation)
    try Data([0,1,2]).write(to:exe)
    let corrupt=try scan("all");precondition(!corrupt.permitsConfirmation)
    print("PASS: 6 same-named CMS profiles × unsigned host and extension, actual consent/loss, corrupt & missing input, exact scope, explicit remapping without touching containers")
}
