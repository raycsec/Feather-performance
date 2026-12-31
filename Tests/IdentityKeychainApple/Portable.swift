import Foundation
@main enum Portable {
    static func main() throws {
        let dir=URL(fileURLWithPath:CommandLine.arguments[1]),pw=try String(contentsOf:dir.appendingPathComponent("password"),encoding:.utf8)
        var items=[String:Data]()
        func resolve(_ id:String)throws->String {try SecretMigration.resolve(legacy:nil,read:{items[id]},
                                           insert:{_ in fatalError("unexpected insert")},retire:{fatalError("unexpected retire")})}
        do {_ = try resolve("empty");fatalError("missing credential was accepted")} catch CredentialError.missing {}
        items["empty"]=Data();items["full"]=Data(pw.utf8)
        let out=try reviewFixture(dir,full:try resolve("full"),empty:try resolve("empty"))
        precondition(out.count==5 && out.values.allSatisfy{$0})
        print("PASS: five production identity/profile checks; explicit empty differs from missing. Host memory store, NOT an Apple Keychain observation.")
    }
}
