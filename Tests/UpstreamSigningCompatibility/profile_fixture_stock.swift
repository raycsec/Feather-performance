// Original parser/model compiled without source edits; OSLog/UIKit imports
// are test stubs. This is stock metadata decode only, not original iOS UI admission.
import Foundation
@main struct StockMetadata {
    static func main() throws {
        let url=URL(fileURLWithPath:CommandLine.arguments[1])
        print(CertificateReader(url).decoded == nil ? "rejected":"decoded")
    }
}
