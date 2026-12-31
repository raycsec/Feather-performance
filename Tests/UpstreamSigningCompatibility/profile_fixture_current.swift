// Only original synthetic input in a new private test store. Real current registration path.
import Foundation
@main struct CurrentMetadata {
    static func main() throws {
        let a=CommandLine.arguments
        let root=URL(fileURLWithPath:a[1],isDirectory:true)
        let profile=URL(fileURLWithPath:a[2])
        let source=root.appendingPathComponent("modern.p12")
        let db=root.appendingPathComponent("private-"+UUID().uuidString,isDirectory:true)
        let docs=db.appendingPathComponent("documents",isDirectory:true)
        let support=db.appendingPathComponent("support",isDirectory:true)
        try FileManager.default.createDirectory(at:docs,withIntermediateDirectories:true)
        let material=PrivateMaterialMigration(documents:docs,support:support)
        let identity=try Data(contentsOf:source), original=try Data(contentsOf:profile)
        let id=UUID().uuidString
        let stage=try material.saveCertificate(id,key:identity,profile:original)
        do {
            _=try CertificateReader.validatedImport(at:stage,password:"fixture-passphrase-with-known-value")
            let reopened=try PrivateMaterialMigration(documents:docs,support:support).privateDirectory(id)
            let leafURL=reopened.appendingPathComponent("identity.p12")
            let profileURL=reopened.appendingPathComponent("profile.mobileprovision")
            guard try Data(contentsOf:leafURL)==identity, try Data(contentsOf:profileURL)==original else {throw CocoaError(.fileReadCorruptFile)}
            let report=PublicSigningInputs.inspect(profileURL,key:leafURL,password:"fixture-passphrase-with-known-value")
            print(report.summary().permitsConfirmation ? "registered-reopened-review-allowed":"registered-reopened-review-blocked")
        } catch let problem as SigningIdentityProblem {
            print("rejected:"+(problem.safeDetail ?? "bounded-refusal"))
        }
    }
}
