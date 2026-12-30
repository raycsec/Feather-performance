import Foundation
import UIKit
import NimbleExtensions
import UniformTypeIdentifiers

@MainActor enum ExternalDocumentRouter {
    // Generic files include renamed or extensionless IPAs. User selection only, regular
    // local sources only; no folder grants, write access, or credential imports.
    static let selectionTypes: [UTType] = [.data]
    private static var active = 0
    @discardableResult static func route(_ urls:[URL], accepted:@escaping @MainActor (URL)->Void,
                      rejected:(@MainActor (String)->Void)? = nil) -> Task<Void,Never>? {
        let reject: @MainActor (String)->Void = rejected ?? { showReason($0) }
        guard !urls.isEmpty else {return nil}
        guard urls.count<=32 && active<2 else {reject(ExternalDocumentKind.limited.guidance);return nil}
        active+=1
        return Task { @MainActor in
            defer { active-=1 }
            var first:ExternalDocumentKind?
            for url in urls {
                guard !Task.isCancelled else {return}
                let kind=await ExternalDocument.recognize(url)
                guard !Task.isCancelled else {return}
                if kind == .appArchive {accepted(url)}
                else if first == nil {first=kind}
            }
            if let first {reject(first.guidance)}
        }
    }
    static func showReason(_ reason:String) {
        guard let presenter=UIApplication.topViewController() else {return}
        UIAlertController.showAlertWithOk(presenter,title:NSLocalizedString("document.title",tableName:"ExternalDocuments",comment:""),message:reason)
    }
}
