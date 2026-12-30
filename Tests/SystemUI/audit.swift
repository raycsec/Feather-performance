// Static policy guard; not an Apple simulator, contrast or VoiceOver test.
import Foundation

func pictographs(_ text: String) -> Bool {
    text.unicodeScalars.contains { s in
        s.properties.isEmojiPresentation || s.value == 0xfe0f || s.value == 0x20e3 ||
            [0x2713, 0x2717, 0x2705, 0x274c].contains(s.value)
    }
}
precondition(pictographs(String(UnicodeScalar(0x1f4e6)!)))
precondition(pictographs("1" + String(UnicodeScalar(0xfe0f)!) + String(UnicodeScalar(0x20e3)!)))
precondition(!pictographs("中文 français العربية 100.0% 1,234"))
let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
var failures: [String] = [], swiftCount = 0, catalogCount = 0
let raster = try NSRegularExpression(pattern: #"(?:\bImage\s*\(\s*|\bUIImage\s*\(\s*named:\s*)\"([^"\\]+)\""#)
for top in ["Feather","FeatherActivity","SharedProgress"] {
    guard let enumerator = fm.enumerator(at: root.appendingPathComponent(top), includingPropertiesForKeys: nil) else { fatalError("missing source folder: \(top)") }
    for case let file as URL in enumerator {
        let ext = file.pathExtension
        guard ["swift","xcstrings"].contains(ext) else { continue }
        let text = try String(contentsOf: file, encoding: .utf8)
        if ext == "xcstrings" { catalogCount += 1 } else { swiftCount += 1 }
        for (i, line) in text.split(separator:"\n", omittingEmptySubsequences:false).enumerated() {
            if pictographs(String(line)) { failures.append("\(file.lastPathComponent):\(i+1): use a localized label / SF Symbol, not an emoji or a glyph-as-icon") }
        }
        if ext == "swift" {
            let ns = text as NSString
            for match in raster.matches(in: text, range:NSRange(location:0,length:ns.length)) {
                let name = ns.substring(with:match.range(at:1))
                // Feather's own named brand artwork. No literal functional-image exceptions.
                if name != "Glyph" { failures.append("\(file.lastPathComponent): named image \(name) is not brand artwork") }
            }
        }
    }
}
guard !failures.isEmpty else {
    print("PASS: \(swiftCount) Swift sources and \(catalogCount) string catalogs; no literal pictographic controls or non-brand named raster UI")
    exit(0)
}
for failure in failures { print(failure) }
exit(1)
