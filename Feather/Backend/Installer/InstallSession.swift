// App-owned operations outlive presentation. Device trust/confirmation remains the platform's responsibility.
import Foundation
import Combine
import UIKit
import IDeviceSwift

enum InstallSessionFailure: LocalizedError {
    case missingBundle, unsafeSelfInstall, rejectedBySystem, transferExpired
    var errorDescription: String? {
        switch self {
        case .missingBundle: return NSLocalizedString("The application bundle is unavailable.", comment: "")
        case .unsafeSelfInstall: return NSLocalizedString("Export this package and update Feather from a separate installation tool.", comment: "")
        case .rejectedBySystem: return NSLocalizedString("iOS did not accept the installation request.", comment: "")
        case .transferExpired: return NSLocalizedString("Transfer expired before confirmed delivery. Check the result before retrying.", comment: "")
        }
    }
}

@MainActor
final class InstallCoordinator {
    static let shared = InstallCoordinator()
    private var sessions = [String: InstallSession]()
    func session(for app: AppInfoPresentable, export: Bool) -> InstallSession {
        // Multiple views of the same bundle must not race two commits. Different bundles can prepare/send independently.
        let key = (export ? "export:" : "install:") + (export ? (app.uuid ?? "") : (app.identifier ?? app.uuid ?? ""))
        if let session = sessions[key] { return session }
        let session = InstallSession(app: app, export: export)
        sessions[key] = session
        session.onRelease = { [weak self, weak session] in
            guard let self, let session, self.sessions[key] === session else { return }
            self.sessions.removeValue(forKey: key)
        }
        session.begin()
        return session
    }
}

@MainActor
final class InstallSession: ObservableObject {
    let operationID = UUID()
    let model: InstallerStatusViewModel
    let app: AppInfoPresentable
    let exporting: Bool
    @Published private(set) var exportedFile: URL?
    @Published private(set) var confirmedInstall = false
    @Published private(set) var waitingForForeground = false
    @Published private(set) var errorMessage: String?
    var onRelease: (() -> Void)?
    private let systemPaired: Bool
    private let cancelSignal = TransferCancellation()
    private var archive: ArchiveHandler?
    private var server: ServerInstaller?
    private var slot = false
    private var systemOwnsArchive = false
    private var observers = Set<AnyCancellable>()
    private var foreground: NSObjectProtocol?
    private var pendingURL: URL?
    private var ended = false
    private var started = false

    init(app: AppInfoPresentable, export: Bool) {
        self.app = app; self.exporting = export
        let paired = UserDefaults.standard.integer(forKey: "Feather.installationMethod") == 1
        systemPaired = paired
        model = InstallerStatusViewModel(isIdevice: paired)
    }
    func begin() {
        guard !started else { return }; started = true
        let jobs = JobCenter.shared
        jobs.start(exporting ? .export : .install, title: exporting ? "Export" : "Install", stage: "Preparing", id: operationID) { [weak self] in
            guard let self else { return }
            self.cancelSignal.cancel()
            // Streaming workers own their file handles; their own defer unwinds. The OTA
            // server has an independent read lease once started and can release it here.
            if self.systemOwnsArchive { self.ended = true; self.closeServerAndRelease() }
        }
        Task { await execute() }
    }
    private func take(_ resource: JobResource) async throws {
        try await JobCenter.shared.acquire(operationID, resource: resource)
        slot = true
    }
    private func give() {
        if slot { slot = false; JobCenter.shared.release(operationID) }
    }
    private func execute() async {
        let id = operationID, jobs = JobCenter.shared, signal = cancelSignal
        do {
            guard let raw=app.uuid, let idVersion=UUID(uuidString:raw), let appURL = Storage.shared.getAppDirectory(for: app), let bid = app.identifier, !bid.isEmpty else { throw InstallSessionFailure.missingBundle }
            guard exporting || bid != Bundle.main.bundleIdentifier else { throw InstallSessionFailure.unsafeSelfInstall }
            let staging = ArchiveHandler(id:idVersion,legacy:LibraryPayload.legacyRoot(id:idVersion,signed:app.isSigned))
            archive = staging
            try await take(.io)
            try jobs.checkRunning(id)
            let package = try await jobs.measuringBytes(id, stage: .packaging) { samples in
                try await staging.archive(progress: { samples.offer($0, $1) }, isCancelled: { signal.isCancelled })
            }
            try jobs.checkRunning(id)
            if exporting {
                jobs.progress(id, stage: "Exporting")
                let name = app.name ?? "Application"
                exportedFile = try await Task.detached(priority: .utility) { try staging.export(package, name: name) }.value
                jobs.finish(id, detail: "Export saved to Files."); ended = true; closeServerAndRelease(); return
            }
            if systemPaired {
                // Paired device upload and signing/archives share a bounded I/O budget. Only
                // the final device install call is serialized; bytes from independent jobs can overlap.
                jobs.progress(id, stage: "Sending package")
                model.$installProgress.dropFirst().sink { [weak self] f in
                    Task { @MainActor in
                        guard let self, case .installing = self.model.status, f.isFinite, (0...1).contains(f) else { return }
                        jobs.progress(id, stage: "Installing", current: Int64((f * 1000).rounded()), total: 1000, unit: .percent)
                    }
                }.store(in: &observers)
                let proxy = InstallationProxy(viewModel: model)
                try await jobs.measuringBytes(id, stage: .sendingPackage, announce: false) { samples in
                    try await proxy.install(at: package, suspend: false, bytesSent: { samples.offer($0, $1) },
                                            isCancelled: { signal.isCancelled }, beforeInstall: { [weak self] in
                        await samples.finish()
                        guard let self else { throw CancellationError() }
                        try await self.enterDevicePhase()
                    })
                }
                try jobs.checkRunning(id)
                // The device installation proxy returned without error; no polling/private status API.
                confirmedInstall = true; jobs.finish(id, detail: "The paired device reported installation success.")
                ended = true; closeServerAndRelease()
            } else {
                give(); try await take(.deviceInstall)
                try jobs.checkRunning(id)
                jobs.progress(id, stage: "Waiting for confirmation")
                let transport = try await ServerInstaller.start(app: app, packageURL: package, bundleVersion: Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String, progress: { [weak self] sent, total in
                    guard let self, !self.ended else { return }
                    jobs.progress(id, stage: "Sending package", current: sent, total: total, unit: .bytes)
                }, delivered: { [weak self] in self?.delivered() }, expired: { [weak self] in self?.expired() })
                server = transport; systemOwnsArchive = true
                try jobs.checkRunning(id)
                pendingURL = transport.installURL
                if UIApplication.shared.applicationState == .active { presentSystemConfirmation() }
                else {
                    waitingForForeground = true
                    foreground = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                        Task { @MainActor in self?.presentSystemConfirmation() }
                    }
                }
            }
        } catch {
            if !ended { ended = true; errorMessage = error.localizedDescription; jobs.stopWithError(id, error, description: "Operation could not be completed. See the installation sheet.") }
            closeServerAndRelease()
        }
    }
    private func enterDevicePhase() async throws {
        give(); try await take(.deviceInstall)
        try JobCenter.shared.checkRunning(operationID)
        JobCenter.shared.setCancellation(operationID, handler: nil)
        JobCenter.shared.progress(operationID, stage: "Installing")
    }
    func presentSystemConfirmation() {
        guard let url = pendingURL, !ended, UIApplication.shared.applicationState == .active else { return }
        pendingURL = nil; waitingForForeground = false
        if let foreground { NotificationCenter.default.removeObserver(foreground); self.foreground = nil }
        UIApplication.shared.open(url, options: [:]) { [weak self] accepted in
            Task { @MainActor in
                guard let self, !accepted, !self.ended else { return }
                self.errorMessage = InstallSessionFailure.rejectedBySystem.localizedDescription
                self.ended = true; JobCenter.shared.fail(self.operationID, message: self.errorMessage!)
                self.closeServerAndRelease()
            }
        }
    }
    private func delivered() {
        guard !ended else { return }; ended = true
        JobCenter.shared.handoff(operationID, detail: "All IPA bytes were delivered. iOS controls confirmation and signature verification; the final installation result is not observable here.")
        give()
        // The system may retry HTTP ranges even after full delivery. Keep its leased
        // source until transport expiry instead of deleting it when the UI disappears.
    }
    private func expired() {
        if !ended {
            ended = true; errorMessage = InstallSessionFailure.transferExpired.localizedDescription
            JobCenter.shared.interrupt(operationID, message: errorMessage!)
        }
        closeServerAndRelease()
    }
    private func closeServerAndRelease() {
        if let foreground { NotificationCenter.default.removeObserver(foreground); self.foreground = nil }
        pendingURL = nil; waitingForForeground = false
        let transport = server; server = nil; systemOwnsArchive = false
        transport?.close()
        give(); observers.removeAll()
        let staging = archive; archive = nil
        Task.detached(priority: .utility) { staging?.clean() }
        onRelease?(); onRelease = nil
    }
}
