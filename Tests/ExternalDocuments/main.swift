import Foundation

@main struct Check {
    static func main() async throws {
        let root=URL(fileURLWithPath:CommandLine.arguments[1])
        let expected:[String:ExternalDocumentKind]=[
            "no-extension":.appArchive,"actual.IPA":.appArchive,"picture.jpg":.appArchive,"large-offset":.appArchive,
            "plain.ipa":.zip,"empty.zip":.zip,"ambiguous":.ambiguous,"no-exe":.damaged,"broken-info":.damaged,
            "bad-crc":.damaged,"truncated.ipa":.damaged,"wrong.ipa":.unknown,"private.ipa":.privateMaterial,
            "binary.plist":.plist,"broken.plist":.damaged,"profile.plist":.plist,"link.ipa":.unavailable,"missing":.unavailable,
            "certificate":.certificate,"pub":.publicKey,"identity.ipa":.pkcs12,"profile":.profile,"ordinary.xml":.unknown,"ambiguous-prefix":.ambiguous]
        let file=root.appendingPathComponent("picture.jpg"),before=try Data(contentsOf:file)
        for (name,type) in expected.sorted(by:{$0.key<$1.key}) {
            let actual=await ExternalDocument.recognize(root.appendingPathComponent(name))
            if actual != type { FileHandle.standardError.write(Data("Fixture \(name): \(actual) != \(type)\n".utf8)); throw CocoaError(.fileReadCorruptFile) }
        }
        let cancelled=Task { await ExternalDocument.recognize(file) };cancelled.cancel()
        let result=await cancelled.value;precondition(result == .cancelled)
        let network=await ExternalDocument.recognize(URL(string:"https://example.invalid/a.ipa")!)
        precondition(network == .unavailable)
        let after=try Data(contentsOf:file);precondition(before==after)
        print("PASS: 24 real content cases, pinned read-only input, ZIP64 beyond 4 GiB, unrelated/ambiguous/damaged/CRC, typed public signing containers, cancellation and remote URL rejection")
    }
}
