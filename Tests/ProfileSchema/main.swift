// Always driven by replay.sh with self-generated inputs in a newly created tempdir.
// No real Apple assurance, iOS installation, database or Keychain claim.
import Foundation
let args=CommandLine.arguments
let inputs=URL(fileURLWithPath:args[1],isDirectory:true),root=URL(fileURLWithPath:args[2],isDirectory:true)
let docs=root.appendingPathComponent("documents"),support=root.appendingPathComponent("support")
try FileManager.default.createDirectory(at:docs,withIntermediateDirectories:true)
let m=PrivateMaterialMigration(documents:docs,support:support),pw="fixture-passphrase-with-known-value"
let key=try Data(contentsOf:inputs.appendingPathComponent("modern.p12"))
for caseName in ["schema-full","schema-thin","schema-native","schema-native-binary","schema-no-platform"] {
    let url=inputs.appendingPathComponent(caseName+".cms"),cms=try Data(contentsOf:url)
    let id=UUID().uuidString,dir=try m.saveCertificate(id,key:key,profile:cms)
    let source=dir.appendingPathComponent("profile.mobileprovision"),staged=try Data(contentsOf:source)
    precondition(staged==cms)
    let publicView=PublicSigningInputs.inspect(source,key:dir.appendingPathComponent("identity.p12"),password:pw)
    precondition(publicView.profile != nil && publicView.allowed?.count==1 &&
                 publicView.identity.map{publicView.allowed?.contains($0.sha256)==true}==true)
    do {
        _=try CertificateReader.validatedImport(at:dir,password:pw)
        print(caseName+" accepted")
    } catch {print(caseName+" refused")}
}
