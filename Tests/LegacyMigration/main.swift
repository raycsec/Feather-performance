import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
private enum Fail:Error {case assertion(String)}
private func check(_ v:Bool,_ s:String)throws{if !v{throw Fail.assertion(s)}}
private func refuse(_ f:()async throws->Void)async throws{do{try await f()}catch{return};throw Fail.assertion("unexpected success")}
@main enum Main {
    static func main()async throws {
        let fm=FileManager.default,t=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let docs=t.appendingPathComponent("Documents"),id=UUID(),v=docs.appendingPathComponent("Signed/"+id.uuidString)
        let app=v.appendingPathComponent("First.app"),dest=t.appendingPathComponent("stage"),cas=t.appendingPathComponent("cas")
        for d in [app,dest]{try fm.createDirectory(at:d,withIntermediateDirectories:true)}
        let file=app.appendingPathComponent("Executable"),codes=app.appendingPathComponent("_CodeSignature")
        try fm.createDirectory(at:codes,withIntermediateDirectories:false)
        let signed=Data((0..<360_000).map{UInt8($0%251)})
        try signed.write(to:file);try fm.setAttributes([.posixPermissions:0o751],ofItemAtPath:file.path)
        try Data("signed-fixture".utf8).write(to:codes.appendingPathComponent("CodeResources"))
        let info=app.appendingPathComponent("Info.plist"), infoBytes=try PropertyListSerialization.data(fromPropertyList:["CFBundleExecutable":"Executable","CFBundleIdentifier":"org.fixture.owned"],format:.binary,options:0)
        try infoBytes.write(to:info)
        let src=try LegacyLibraryAnchor(anchor:docs,components:["Signed",id.uuidString],strict:true)
        try check(try src.estimate().logical==UInt64(360014+infoBytes.count),"metadata preview")
        let stage=try await LegacySnapshotIO.stage(src,into:dest,cancelled:{false},progress:{_,_ in})
        try check(try Data(contentsOf:stage.appendingPathComponent("Executable"))==signed,"unchanged bytes")
        try await LegacySigningAdmission.check(stage,cancelled:{false})
        let plist=stage.appendingPathComponent("Info.plist")
        let bad=try PropertyListSerialization.data(fromPropertyList:["CFBundleExecutable":"../../outside"],format:.xml,options:0)
        try bad.write(to:plist)
        try await refuse{try await LegacySigningAdmission.check(stage,cancelled:{false})}
        try infoBytes.write(to:plist)
        let alias=stage.appendingPathComponent("Alias")
        try fm.createSymbolicLink(atPath:alias.path,withDestinationPath:"Executable")
        try await refuse{try await LegacySigningAdmission.check(stage,cancelled:{false})}
        try fm.removeItem(at:alias)
        try Data([5]).write(to:stage.appendingPathComponent("Executable"))
        try check(try Data(contentsOf:file)==signed,"isolated writable inode")
        let a=try await LegacySnapshotIO.operate(store:cas,id:id,source:src)
        let second=UUID();let b=try await LegacySnapshotIO.operate(store:cas,id:second,source:src)
        try check(a.name==b.name && a.seal != b.seal,"authenticated per-version capture")
        let pool=cas.appendingPathComponent("objects");let shards=try fm.contentsOfDirectory(at:pool,includingPropertiesForKeys:nil)
        let objects=try shards.flatMap{try fm.contentsOfDirectory(at:$0,includingPropertiesForKeys:nil)}
        try check(objects.count==3,"two migrated versions share just three canonical bodies")
        let lock=try LegacyVersionLease.acquire([id]);try await refuse{_=try LegacyVersionLease.acquire([id])}
        lock.release();(try LegacyVersionLease.acquire([id])).release()
        let external=t.appendingPathComponent("outside");try Data([7,8,9]).write(to:external)
        let escape=app.appendingPathComponent("CodeResourcesLink");try fm.createSymbolicLink(at:escape,withDestinationURL:external)
        let d2=t.appendingPathComponent("refused");try fm.createDirectory(at:d2,withIntermediateDirectories:false)
        try await refuse{_=try await LegacySnapshotIO.stage(src,into:d2,cancelled:{false},progress:{_,_ in})}
        try check(try fm.contentsOfDirectory(atPath:d2.path).isEmpty,"unsafe input never exposed to signer")
        try check(try Data(contentsOf:external)==Data([7,8,9]),"outside preserved")
        try fm.removeItem(at:escape)
        try fm.linkItem(at:external,to:escape)
        try await refuse{_=try await LegacySnapshotIO.stage(src,into:d2,cancelled:{false},progress:{_,_ in})}
        try fm.removeItem(at:escape)
        try fm.createDirectory(at:v.appendingPathComponent("Second.app"),withIntermediateDirectories:false)
        try await refuse{_=try LegacyLibraryAnchor(anchor:docs,components:["Signed",id.uuidString],strict:false)}
        let relocated=docs.appendingPathComponent("Actual");try fm.moveItem(at:docs.appendingPathComponent("Signed"),to:relocated)
        try fm.createSymbolicLink(at:docs.appendingPathComponent("Signed"),withDestinationURL:relocated)
        try await refuse{try src.verify()};try await refuse{_=try LegacyLibraryAnchor(anchor:docs,components:["Signed",id.uuidString],strict:false)}
        print("PASS: direct-only display, FD capture, shared signed resources, private writable copy, escape/hardlink/ancestor rejection, version leases")
    }
}
