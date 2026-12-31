#if targetEnvironment(simulator)
import Foundation

/// Only embedded in the separate fresh simulator executable. The regular, private
/// store uses that disposable app's own document/support/Keychain namespace.
enum P9FixtureReview {
    private static let members=["modern-pbmac1.p12","modern-ber.p12"]
    private enum Stop:Error {case fixture,admission,scope}
    static func stage(input:URL,password:String)throws->[String:String] {
        var ids:[String:String]=[:]
        let profile=input.appendingPathComponent("member.cms")
        for member in members {
            let key=input.appendingPathComponent(member),id=UUID().uuidString
            let source=try Data(contentsOf:key)
            guard PublicSigningInputs.publicContainerKind(source)==3 else {throw Stop.fixture}
            let stage=try PrivateMaterialStore.saveCertificate(id,key:key,profile:profile)
            let stored=stage.appendingPathComponent("identity.p12"),pub=stage.appendingPathComponent("profile.mobileprovision")
            try PublicSigningInputs.validateImport(pub,key:stored,password:password)
            let privateBytes=try Data(contentsOf:stored),original=try Data(contentsOf:key)
            guard privateBytes==source && original==source else {throw Stop.fixture}
            ids[member]=id
        }
        return ids
    }
    static func reopen(input:URL,ids:[String:String],password:String)throws->[String:Bool] {
        guard Set(ids.keys)==Set(members), Set(ids.values).count==members.count,
              ids.values.allSatisfy({ UUID(uuidString:$0)?.uuidString==$0 }) else {throw Stop.fixture}
        let expected=try String(contentsOf:input.appendingPathComponent("public-leaf-sha256"),encoding:.utf8)
        let profile=input.appendingPathComponent("member.cms")
        let real=try Data(contentsOf:profile)
        for member in members {
            guard let id=ids[member] else {throw Stop.fixture}
            let stage=try PrivateMaterialStore.certificateDirectory(id)
            let key=stage.appendingPathComponent("identity.p12"),pub=stage.appendingPathComponent("profile.mobileprovision")
            let a=try Data(contentsOf:key),b=try Data(contentsOf:input.appendingPathComponent(member)),c=try Data(contentsOf:pub)
            guard a==b && c==real else {throw Stop.fixture}
            let inputs=PublicSigningInputs.inspect(pub,key:key,credential:.available(password))
            guard inputs.identity?.sha256==expected,inputs.allowed?.contains(expected)==true,
                  inputs.summary().permitsConfirmation, ReviewedSigningMaterial(inputs) != nil else {throw Stop.admission}
            let wrong=PublicSigningInputs.inspect(input.appendingPathComponent("other.cms"),key:key,credential:.available(password))
            guard !wrong.summary().permitsConfirmation else {throw Stop.scope}
        }
        for (source,provided) in [("damaged.p12",password),("modern-pbmac1.p12","not-the-fixture-secret")] {
            do {
                try PublicSigningInputs.validateImport(profile,key:input.appendingPathComponent(source),password:provided)
                throw Stop.admission
            } catch SigningIdentityProblem.passwordOrIntegrity { /* expected authenticated refusal */ }
        }
        for member in members { if let id=ids[member] {try PrivateMaterialStore.deleteCertificates(id)} }
        return ["reopenedModernAndBERFromPrivateStore":true,"untouchedExactSourcesVerified":true,"noImportOnDamagedMACOrWrongCredential":true]
    }
}
#endif
