#if targetEnvironment(simulator)
import Foundation

/// Only embedded in the separate fresh simulator executable. The regular, private
/// store uses that disposable app's own document/support/Keychain namespace.
enum P9ProbeIssue:String,Error {case source,storage,identity,authorization,integrity,algorithm,fixtureMetadata}

enum P9FixtureReview {
    private static let members=["modern-pbmac1.p12","modern-ber.p12"]
    static func stage(input:URL,password:String)throws->[String:String] {
        var ids:[String:String]=[:]
        let profile=input.appendingPathComponent("member.cms")
        let absent=input.appendingPathComponent(UUID().uuidString)
        do {
            _=try PrivateMaterialStore.saveCertificate(UUID().uuidString,key:absent,profile:profile)
            throw P9ProbeIssue.source
        } catch CertificateSourceReadError.identity {}
        do {
            _=try PrivateMaterialStore.saveCertificate(UUID().uuidString,key:input.appendingPathComponent(members[0]),profile:absent)
            throw P9ProbeIssue.source
        } catch CertificateSourceReadError.profile {}
        for member in members {
            let key=input.appendingPathComponent(member),id=UUID().uuidString
            let source=try Data(contentsOf:key)
            guard PublicSigningInputs.publicContainerKind(source)==3 else {throw P9ProbeIssue.source}
            let stage:URL
            do { stage=try PrivateMaterialStore.saveCertificate(id,key:key,profile:profile) }
            catch { throw P9ProbeIssue.storage }
            let stored=stage.appendingPathComponent("identity.p12")
            do {
                let actual=try CertificateReader.validatedImport(at:stage,password:password)
                guard actual.Version==1 else {throw P9ProbeIssue.fixtureMetadata}
            }
            catch SigningIdentityProblem.pbmac1Unavailable {throw P9ProbeIssue.algorithm}
            catch SigningIdentityProblem.unsupportedProtection {throw P9ProbeIssue.algorithm}
            catch SigningIdentityProblem.unsupportedContainer {throw P9ProbeIssue.algorithm}
            catch SigningIdentityProblem.passwordOrIntegrity {throw P9ProbeIssue.integrity}
            catch {throw P9ProbeIssue.identity}
            let privateBytes=try Data(contentsOf:stored),original=try Data(contentsOf:key)
            guard privateBytes==source && original==source else {throw P9ProbeIssue.source}
            ids[member]=id
        }
        return ids
    }
    static func reopen(input:URL,ids:[String:String],password:String)throws->[String:Bool] {
        guard Set(ids.keys)==Set(members), Set(ids.values).count==members.count,
              ids.values.allSatisfy({ UUID(uuidString:$0)?.uuidString==$0 }) else {throw P9ProbeIssue.source}
        let expected=try String(contentsOf:input.appendingPathComponent("public-leaf-sha256"),encoding:.utf8)
        let profile=input.appendingPathComponent("member.cms")
        let real=try Data(contentsOf:profile)
        for member in members {
            guard let id=ids[member] else {throw P9ProbeIssue.source}
            let stage=try PrivateMaterialStore.certificateDirectory(id)
            let key=stage.appendingPathComponent("identity.p12"),pub=stage.appendingPathComponent("profile.mobileprovision")
            let a=try Data(contentsOf:key),b=try Data(contentsOf:input.appendingPathComponent(member)),c=try Data(contentsOf:pub)
            guard a==b && c==real else {throw P9ProbeIssue.source}
            let inputs=PublicSigningInputs.inspect(pub,key:key,credential:.available(password))
            guard inputs.identity?.sha256==expected,inputs.allowed?.contains(expected)==true,
                  inputs.summary().permitsConfirmation, ReviewedSigningMaterial(inputs) != nil else {throw P9ProbeIssue.identity}
            let wrong=PublicSigningInputs.inspect(input.appendingPathComponent("other.cms"),key:key,credential:.available(password))
            guard !wrong.summary().permitsConfirmation else {throw P9ProbeIssue.authorization}
        }
        for (source,provided) in [("damaged.p12",password),("modern-pbmac1.p12","not-the-fixture-secret")] {
            do {
                try PublicSigningInputs.validateImport(profile,key:input.appendingPathComponent(source),password:provided)
                throw P9ProbeIssue.identity
            } catch SigningIdentityProblem.passwordOrIntegrity { /* expected authenticated refusal */ }
        }
        for member in members { if let id=ids[member] {try PrivateMaterialStore.deleteCertificates(id)} }
        return ["reopenedModernAndBERFromPrivateStore":true,"untouchedExactSourcesVerified":true,"noImportOnDamagedMACOrWrongCredential":true]
    }
}
#endif
