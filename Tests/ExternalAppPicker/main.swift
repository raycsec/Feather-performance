// Disposable metadata fixtures. Headers are not valid applications; never install them.
import Foundation
import Darwin

let fm=FileManager.default, root=URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("Fixture.app")
func create(_ base:URL,_ exe:String,_ kind:UInt32,_ bundleType:String) throws {
    try fm.createDirectory(at:base,withIntermediateDirectories:true)
    let dict=["CFBundleExecutable":exe,"CFBundleIdentifier":"org.example.fixture","CFBundlePackageType":bundleType,"CFBundleVersion":"1"]
    try PropertyListSerialization.data(fromPropertyList:dict,format:.binary,options:0).write(to:base.appendingPathComponent("Info.plist"))
    let program=base.appendingPathComponent(exe)
    var header:[UInt32]=[0xfeedfacf,0x0100000c,0,kind,1,24,0,0,0x2c,24,56,0,0,0]
    try header.withUnsafeMutableBytes { try Data($0).write(to:program) }
    precondition(chmod(program.path,0o755)==0)
}
func inspect() throws -> ExternalAppInspection {
    var tree:OpaquePointer?
    guard fe_app_tree_select(root.path,&tree,nil,nil)==0,let tree else { throw ExternalAppError.select }
    defer { fe_app_tree_close(tree) }
    return try ExternalAppInspection.inspect(tree,cancelled:{false})
}
let nested=root.appendingPathComponent("PlugIns/Edit.appex"), framework=nested.appendingPathComponent("Frameworks/Example.framework")
try create(root,"Main",2,"APPL");try create(nested,"Edit",2,"XPC!");try create(framework,"Example",6,"FMWK")
let first=try inspect()
precondition(first.identifier=="org.example.fixture" && first.executable=="Main" && first.signatureCandidate==false && first.generation.count==32)
let again=try inspect(); precondition(again.generation==first.generation)
try Data([42]).write(to:root.appendingPathComponent("Resource"))
let changed=try inspect(); precondition(changed.generation != first.generation)
try fm.removeItem(at:framework.appendingPathComponent("Example"))
precondition((try? inspect()) == nil)
try create(framework,"Example",6,"FMWK")
var unsafe=["CFBundleIdentifier":"org.example.fixture","CFBundleExecutable":"../Main"]
try PropertyListSerialization.data(fromPropertyList:unsafe,format:.binary,options:0).write(to:nested.appendingPathComponent("Info.plist"))
precondition((try? inspect()) == nil)
try create(nested,"Edit",2,"XPC!")
try fm.createSymbolicLink(atPath:root.appendingPathComponent("escape").path,withDestinationPath:"../")
precondition((try? inspect()) == nil)
print("PASS: nested declared programs, missing executable, unsafe path, symlink, stable + changed inventory.")
