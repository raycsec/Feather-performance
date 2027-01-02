// Exercise the actual import, private-store reopen and pre-sign review functions.
import Foundation
@main struct Reopen {
    static func main() throws {
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath, isDirectory:true)
        func url(_ name:String)->URL { root.appendingPathComponent(name) }
        let password="fixture-passphrase-with-known-value"
        let expected=try String(contentsOf:url("leaf.sha256"),encoding:.utf8)
        let docs=url("documents"),support=url("support")
        try FileManager.default.createDirectory(at:docs,withIntermediateDirectories:false)
        let store=PrivateMaterialMigration(documents:docs,support:support)
        let profile=url("leaf.mobileprovision"),other=url("other.mobileprovision")
        let envelope=try Data(contentsOf:profile)
        for name in ["old","aes-key"] {
            let source=url(name+".p12"),original=try Data(contentsOf:source)
            try PublicSigningInputs.validateImport(profile,key:source,password:password)
            let id=UUID().uuidString
            _=try store.saveCertificate(id,key:original,profile:envelope)
            let dir=try PrivateMaterialMigration(documents:docs,support:support).privateDirectory(id)
            let model=try CertificateReader.validatedImport(at:dir,password:password)
            precondition(model.Name=="RC2 certificate safe fixture")
            let saved=dir.appendingPathComponent("identity.p12"), receipt=dir.appendingPathComponent("profile.mobileprovision")
            let persisted=try Data(contentsOf:saved),originalAgain=try Data(contentsOf:source)
            precondition(persisted==original && originalAgain==original)
            let review=PublicSigningInputs.inspect(receipt,key:saved,password:password)
            precondition(review.summary().permitsConfirmation && ReviewedSigningMaterial(review) != nil && review.identity?.sha256 == expected)
            do { _=try CertificateReader.validatedImport(at:dir,password:"wrong-fixed-value"); preconditionFailure("wrong credential admitted") }
            catch let issue as SigningIdentityProblem { precondition(issue == .passwordOrIntegrity) }
            let denied=PublicSigningInputs.inspect(other,key:saved,password:password)
            precondition(!denied.summary().permitsConfirmation && denied.summary().checks.contains{$0.label == "Authorized certificate" && $0.verdict == .blocked})
            do { try PublicSigningInputs.validateImport(other,key:saved,password:password); preconditionFailure("unlisted certificate admitted") }
            catch let issue as SigningIdentityProblem { precondition(issue == .certificateNotListed) }
        }
        for name in ["missing-mac","damaged","trailing","cert-only","ambiguous"] {
            let review=PublicSigningInputs.inspect(profile,key:url(name+".p12"),password:password)
            precondition(!review.summary().permitsConfirmation && ReviewedSigningMaterial(review) == nil)
        }
        print("PASS: both RC2 certificate-safe identities opened in the actual import, private-copy reopen and review; wrong password, mismatched profile and malformed/incomplete controls refused.")
    }
}
