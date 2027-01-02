// The library owns this delegate, not a sheet built around a document picker.
// A native cancellation/dismissal contains no URL and must never start an import.
import SwiftUI
import UIKit
import OSLog

@MainActor final class LibraryArchivePicker: NSObject, ObservableObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    fileprivate weak var anchor: UIViewController?
    private var active: UIDocumentPickerViewController?
    private weak var lastPresentation: UIDocumentPickerViewController?
    private var pending = LibrarySelectionOnce<ObjectIdentifier>()
    private static let log = Logger(subsystem: "com.raysec.feather", category: "LibraryPicker")

    func open(multiple: Bool) {
        let receiver = LibraryFileImport.shared
        guard !receiver.busy else { return }
        if let active {
            guard !active.isBeingPresented, active.presentingViewController == nil else { return }
            // Only an explicit new tap can retire an already detached controller.
            _ = pending.finish(ObjectIdentifier(active))
            self.active = nil
        }
        guard let host = anchor, let scene = host.viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive else { unavailable(); return }
        var ancestor: UIViewController? = host
        while let current = ancestor {
            guard !current.isBeingDismissed, current.presentedViewController == nil else { unavailable(); return }
            ancestor = current.parent
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: ExternalDocumentRouter.selectionTypes, asCopy: false)
        picker.allowsMultipleSelection = multiple
        picker.shouldShowFileExtensions = true
        picker.modalPresentationStyle = .formSheet
        picker.delegate = self
        guard pending.begin(ObjectIdentifier(picker)) else { return }
        active = picker
        lastPresentation = picker
        Self.log.notice("requested multiple=\(multiple, privacy: .public)")
        picker.presentationController?.delegate = self
        host.present(picker, animated: true) { [weak self, weak picker] in
            guard let self, let picker, self.active === picker else { return }
            picker.presentationController?.delegate = self
            Self.log.notice("presented")
        }
    }
    private func unavailable() {
        Self.log.notice("presentation-unavailable")
        LibraryFileImport.shared.receive(.failure(CocoaError(.featureUnsupported)))
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard active === controller, pending.finish(ObjectIdentifier(controller)) else { return }
        active = nil
        Self.log.notice("did-pick count=\(urls.count, privacy: .public)")
        // Synchronously acquire all read leases before returning to Files.
        if urls.isEmpty { LibraryFileImport.shared.receive(.failure(CocoaError(.fileReadUnknown))) }
        else { LibraryFileImport.shared.receive(.success(urls)) }
        // UIKit owns the dismissal. Do not invoke an extra dismiss on the parent.
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard active === controller, pending.finish(ObjectIdentifier(controller)) else { return }
        active = nil
        Self.log.notice("cancelled")
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === lastPresentation else { return }
        // This is not evidence that Open was pressed; provider/dismiss callbacks may
        // race. Never consume a real selected URL from this notification.
        Self.log.notice("presentation-ended")
    }
}
struct LibraryArchivePickerAnchor: UIViewControllerRepresentable {
    let owner: LibraryArchivePicker
    final class Host: UIViewController {
        weak var owner: LibraryArchivePicker?
        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            view.isUserInteractionEnabled = false
        }
    }
    func makeUIViewController(context: Context) -> Host {
        let host = Host(); host.owner = owner; owner.anchor = host; return host
    }
    func updateUIViewController(_ host: Host, context: Context) {}
    static func dismantleUIViewController(_ host: Host, coordinator: Void) {
        if host.owner?.anchor === host { host.owner?.anchor = nil }
    }
}
