// Executes only against the script's freshly generated data and a new private
// store under its test root. Never uses PrivateMaterialStore's default paths.
import Foundation
@main struct Reopen {
    static let password="fixture-passphrase-with-known-value"
    static func main() throws {
        let a=CommandLine.arguments
        guard a.count==3 else { throw CocoaError(.fileReadUnknown) }
        let root=URL(fileURLWithPath:a[1],isDirectory:true), modern=a[2]=="modern"
        let docs=root.appendingPathComponent("private-documents",isDirectory:true)
        let support=root.appendingPathComponent("private-support",isDirectory:true)
        try FileManager.default.createDirectory(at:docs,withIntermediateDirectories:false)
        let material=PrivateMaterialMigration(documents:docs,support:support)
        let profile=root.appendingPathComponent("profile.mobileprovision"),other=root.appendingPathComponent("mismatch.mobileprovision")
        let envelope=try Data(contentsOf:profile)
        let classic=["modern","outer-ber","wide-ber"]
        let advanced=["pbmac1","pbmac1-default-omitted","pbmac1-default-explicit"]
        var observedLeaf:String?
        for name in classic+advanced {
            let src=root.appendingPathComponent(name+".p12")
            let original=try Data(contentsOf:src)
            precondition(PublicSigningInputs.publicContainerKind(original)==3)
            if !modern && advanced.contains(name) {
                try rejected(profile,src,password,.pbmac1Unavailable)
                continue
            }
            try PublicSigningInputs.validateImport(profile,key:src,password:password)
            let certID=UUID().uuidString
            let dest=try material.saveCertificate(certID,key:original,profile:envelope)
            let admitted=try CertificateReader.validatedImport(at:dest,password:password)
            precondition(admitted.Name=="Local functional fixture" && admitted.Version==1)
            let current=try PrivateMaterialMigration(documents:docs,support:support).privateDirectory(certID)
            precondition(dest.standardizedFileURL.path==current.standardizedFileURL.path)
            let pair=current.appendingPathComponent("identity.p12"),receipt=current.appendingPathComponent("profile.mobileprovision")
            let saved=try Data(contentsOf:pair),pub=try Data(contentsOf:receipt),unchanged=try Data(contentsOf:src)
            precondition(saved==original && pub==envelope && unchanged==original)
            let evidence=PublicSigningInputs.inspect(receipt,key:pair,password:password)
            precondition(evidence.summary().permitsConfirmation && ReviewedSigningMaterial(evidence) != nil)
            if let initial=observedLeaf {precondition(initial==evidence.identity?.sha256)}else{observedLeaf=evidence.identity?.sha256}
            let wrong=PublicSigningInputs.inspect(other,key:pair,password:password)
            precondition(!wrong.summary().permitsConfirmation && wrong.summary().checks.contains{$0.label=="Authorized certificate" && $0.verdict == .blocked})
            try rejected(profile,pair,"not-the-known-fixture-password",.passwordOrIntegrity)
        }
        let legal=root.appendingPathComponent("modern.p12"),source=try Data(contentsOf:legal)
        func schema(_ s:String)->URL { root.appendingPathComponent(s+".cms") }
        for variant in ["schema-full","schema-thin","schema-native","schema-native-binary","schema-no-platform"] {
            let file=schema(variant),bytes=try Data(contentsOf:file),id=UUID().uuidString
            let dir=try material.saveCertificate(id,key:source,profile:bytes)
            let entry=try CertificateReader.validatedImport(at:dir,password:password)
            let reopened=try PrivateMaterialMigration(documents:docs,support:support).privateDirectory(id)
            let staged=reopened.appendingPathComponent("profile.mobileprovision")
            let saved=try Data(contentsOf:staged), original=try Data(contentsOf:file)
            precondition(saved==bytes && original==bytes)
            precondition(entry.TeamIdentifier==["TEAM000001"] && entry.DeveloperCertificates?.count==1)
            let inputs=PublicSigningInputs.inspect(staged,key:reopened.appendingPathComponent("identity.p12"),password:password)
            precondition(inputs.summary().permitsConfirmation == (variant != "schema-no-platform"))
            if variant=="schema-full" {
                precondition(entry.AppIDName=="Test only" && entry.ProvisionedDevices?.count==1 && entry.IsXcodeManaged==false && entry.PPQCheck==false && entry.derEncodedProfile != nil)
            } else if variant=="schema-thin" {
                precondition(entry.Name==nil && entry.AppIDName==nil && entry.TeamName==nil && entry.Version==nil && entry.TimeToLive==nil)
            } else if variant=="schema-native" || variant=="schema-native-binary" {
                let native=entry.Entitlements?["org.example.future"]?.value as? [String:Any]
                precondition(native?["stamp"] is Date && native?["opaque"] as? Data == Data("fixture bytes".utf8))
                let t=inputs.target(0,id:"org.example.p9",evidence:.xml(["org.example.future":"unproven"]))
                precondition(t.checks.contains{$0.requiresExternalEntitlementReview})
            }
        }
        for (name,err) in [("schema-empty-team",SigningIdentityProblem.profileField(.team)),("schema-wrong-team-type",.profileField(.team)),
                           ("schema-wrong-profile-member",.certificateNotListed),("schema-non-certificate",.profileField(.certificates)),
                           ("schema-bad-dates",.profileField(.expiration)),("schema-wrong-prefix",.profileField(.appID)),
                           ("schema-incorrect-grants",.profileField(.grants)),("schema-bad-ppq",.profileField(.ppq)),
                           ("schema-not-plist",.profilePlist),("schema-not-dictionary",.profilePlist),("schema-truncated",.profileCMS)] {
            try rejected(schema(name),legal,password,err)
            let b=try Data(contentsOf:schema(name))
            let dir=try material.saveCertificate(UUID().uuidString,key:source,profile:b)
            do { _=try CertificateReader.validatedImport(at:dir,password:password);preconditionFailure("ineligible registration") }
            catch let e as SigningIdentityProblem {precondition(e == err)}
        }
        try rejected(legal,legal,password,.profileCMS)
        try rejected(root.appendingPathComponent("absent.cms"),legal,password,.profileUnreadable)
        print("PASS same-generation schema matrix: 5 complete/optional/opaque XML+binary detections and 13 distinct input/authority refusals")
        try rejected(profile,root.appendingPathComponent("missing-integrity.p12"),password,.missingIntegrity)
        try rejected(profile,root.appendingPathComponent("damaged-mac.p12"),password,.passwordOrIntegrity)
        try rejected(profile,root.appendingPathComponent("cert-only.p12"),password,.incompleteIdentity)
        try rejected(profile,root.appendingPathComponent("no-paired-leaf.p12"),password,.incompleteIdentity)
        let declared=SigningIdentityProblem.unsupportedProtection(.authenticatedContent,[.hmacSHA256,.pbes2,.pbkdf2,.aes256])
        try rejected(profile,root.appendingPathComponent("authenticated-content-unavailable.p12"),password,declared)
        let report=PublicSigningInputs.inspect(profile,key:root.appendingPathComponent("authenticated-content-unavailable.p12"),password:password)
        precondition(!report.summary().permitsConfirmation && ReviewedSigningMaterial(report)==nil)
        let visible=declared.displayText(using:{$0})
        precondition(visible.contains("integrity check passed") && visible.contains("PBKDF2") && !visible.contains("55555") && !visible.contains(password))
        // This object deliberately contains no identity and no legitimate MAC.
        let unknown=PublicSigningInputs.inspect(profile,key:root.appendingPathComponent("unknown-scheme.p12"),password:password)
        precondition(!unknown.summary().permitsConfirmation && ReviewedSigningMaterial(unknown)==nil && unknown.identityProblem == .unsupportedProtection(.integrityUnavailable,[]))
        do {
            _=try PublicSigningInputs.validateImport(root.appendingPathComponent("no-such-input.cms"),
                key:root.appendingPathComponent("modern.p12"),password:password,privateRegistration:true)
            preconditionFailure("missing private profile was accepted")
        } catch let issue as SigningIdentityProblem {
            precondition(issue == .profileImportRead(.privateCopy))
            precondition(issue.safeDetail == "PROFILE-STAGED-READ")
            precondition(SigningIdentityProblem.profileImportRead(.selected).safeDetail == "PROFILE-SOURCE-READ")
        }
        print("PASS original durable bytes and profile, exact leaf, restored normal review, mismatched profile and authenticated refusals")
    }
    static func rejected(_ profile:URL,_ key:URL,_ pwd:String,_ reason:SigningIdentityProblem)throws {
        do {try PublicSigningInputs.validateImport(profile,key:key,password:pwd);preconditionFailure("unverified input admitted")}
        catch let x as SigningIdentityProblem {precondition(x==reason)}
    }
}
