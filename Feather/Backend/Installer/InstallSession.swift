// App-owned operations outlive presentation. Device trust/confirmation remains the platform's responsibility.
import Foundation
import Combine
import UIKit
import IDeviceSwift

enum InstallSessionFailure: LocalizedError {
    case missingBundle, unsafeSelfInstall, rejectedBySystem, transferExpired
    var errorDescription: String? { diagnosticReason.summary }
    var recoverySuggestion: String? { diagnosticReason.nextStep }
}

@MainActor
final class InstallCoordinator {
    static let shared = InstallCoordinator()
    private var sessions = [String: InstallSession]()
    func session(for app: AppInfoPresentable, export: Bool) -> InstallSession {
        // Different signed versions can share a bundle identifier. Never return the
        // other version's session; only the final system installation lane is serialized.
        let key = (export ? "export:" : "install:") + (app.isSigned ? "signed:" : "imported:") + (app.uuid ?? UUID().uuidString)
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
    /// A temporary, locally created IPA owns its private workspace; never fake a library row.
    func session(for package: ExternalRunPackage) -> InstallSession {
        let key = "temporary:" + package.id.uuidString
        if let session = sessions[key] { return session }
        let session = InstallSession(package: package)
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

    var onRelease: (() -> Void)?
    private let systemPaired: Bool
    private let cancelSignal = TransferCancellation()
    private var archive: ArchiveHandler?
    private var temporary: ExternalRunPackage?
    private var server: ServerInstaller?
    private var slot = false
    private var systemOwnsArchive = false
    private var observers = Set<AnyCancellable>()
    private var foreground: NSObjectProtocol?
    private var foregroundWait: CheckedContinuation<Void, Error>?
    private var foregroundTimeout: Task<Void, Never>?
    private var foregroundDeadline: UInt64 = 0
    private var foregroundAllowance = UInt64(FOTA_WAIT_FRONT) * 1_000_000_000
    private var ended = false
    private var started = false

    init(app: AppInfoPresentable, export: Bool) {
        self.app = app; self.exporting = export
        let paired = UserDefaults.standard.integer(forKey: "Feather.installationMethod") == 1
        systemPaired = paired
        model = InstallerStatusViewModel(isIdevice: paired)
    }
    fileprivate init(package: ExternalRunPackage) {
        temporary = package
        app = package.metadata; exporting = false
        let paired = package.paired
        systemPaired = paired
        model = InstallerStatusViewModel(isIdevice: paired)
    }
    func begin() {
        guard !started else { return }; started = true
        let jobs = JobCenter.shared
        jobs.start(exporting ? .export : .install, title: exporting ? "Export" : "Install", stage: "Preparing", id: operationID) { [weak self] in
            guard let self else { return }
            self.cancelSignal.cancel()
            self.resolveForeground(.failure(CancellationError()))
            // Streaming workers own their file handles; their own defer unwinds. The OTA
            // server has an independent read lease once started and can release it here.
            if self.systemOwnsArchive { self.ended = true; self.closeServerAndRelease() }
        }
        jobs.noteInput(operationID, bundleID: app.identifier)
        Task { await execute() }
    }
    private func take(_ resource: JobResource, inputBytes: Int64? = nil) async throws {
        try await JobCenter.shared.acquire(operationID, resource: resource, inputBytes: inputBytes)
        slot = true
    }
    private func give() {
        if slot { slot = false; JobCenter.shared.release(operationID) }
    }
    private func execute() async {
        let id = operationID, jobs = JobCenter.shared, signal = cancelSignal
        do {
            guard let bid = app.identifier, !bid.isEmpty else { throw InstallSessionFailure.missingBundle }
            guard exporting || bid != Bundle.main.bundleIdentifier else { throw InstallSessionFailure.unsafeSelfInstall }
            let package: URL?, bundleVersion: String?
            let stream: VirtualOTAByteSource?
            if let temporary {
                // Package construction has already completed and verified the
                // source generation; its lease remains held until transport ends.
                guard !exporting else { throw InstallSessionFailure.missingBundle }
                try jobs.checkRunning(id)
                stream = temporary.byteSource
                package = stream == nil ? temporary.file : nil
                bundleVersion = temporary.bundleVersion
            } else {
                stream=nil
                guard let raw=app.uuid, let idVersion=UUID(uuidString:raw), let appURL = Storage.shared.getAppDirectory(for: app) else {
                    throw InstallSessionFailure.missingBundle
                }
                if !exporting {
                    if let identity = Storage.shared.getCertificate(from: app) {
                        if identity.revoked == true { throw NSError(domain: "Feather.InstallEligibility", code: 3) }
                        if let end = identity.expiration, end <= Date() { throw NSError(domain: "Feather.InstallEligibility", code: 2) }
                    }
                    if LibraryPayload.publishedSnapshot(idVersion) && !ImportInspection.hasHint(raw) {
                        throw NSError(domain: "Feather.InstallEligibility", code: 1)
                    }
                }
                let staging = ArchiveHandler(id:idVersion,legacy:LibraryPayload.legacyRoot(id:idVersion,signed:app.isSigned),signed:app.isSigned)
                archive = staging
                try await staging.reserveSnapshot(isCancelled: { signal.isCancelled })
                try await take(.io)
                try jobs.checkRunning(id)
                package = try await jobs.measuringBytes(id, stage: .packaging) { samples in
                    try await staging.archive(progress: { samples.offer($0, $1) }, isCancelled: { signal.isCancelled },
                                              requireInstallCandidate: !exporting)
                }
                bundleVersion = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            }
            try jobs.checkRunning(id)
            if exporting {
                guard let package,let staging = archive else { throw InstallSessionFailure.missingBundle }
                let name = app.name ?? "Application"
                exportedFile = try await jobs.measuringBytes(id, stage: .exporting) { samples in
                    try await Task.detached(priority: .utility) {
                        try staging.export(package, name: name, isCancelled: { signal.isCancelled }, progress: { samples.offer($0, $1) })
                    }.value
                }
                jobs.finish(id, detail: issueText("The package was exported to Files.")); ended = true; closeServerAndRelease(); return
            }
            if systemPaired {
                guard let package,stream == nil else {throw OTATransportError.unavailable}
                // Hand off a completed file from the local I/O lane to the network
                // lane. The native final device call remains serial and is never replayed.
                give()
                let length = await Task.detached(priority: .utility) { JobInputSize.file(package) }.value
                try await take(.network, inputBytes: length)
                try jobs.checkRunning(id)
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
                confirmedInstall = true; jobs.finish(id, detail: issueText("The paired device reported success for this installation attempt."))
                ended = true; closeServerAndRelease()
            } else {
                give()
                jobs.progress(id, stage: "Waiting for confirmation")
                // A prepared request in the background must not monopolize the
                // final device slot, start a listener or present a system prompt.
                // A foreground transition during listener creation is checked again.
                try await acquireForegroundSlot()
                try jobs.checkRunning(id)
                let transport = try await ServerInstaller.start(app: app, packageURL: package, bundleVersion: bundleVersion, byteSource: stream, progress: { [weak self] sent, total in
                    guard let self, !self.ended else { return }
                    jobs.progress(id, stage: "Sending package", current: sent, total: total, unit: .bytes)
                }, delivered: { [weak self] in self?.delivered() }, expired: { [weak self] in self?.expired() },
                   invalidated: { [weak self] in self?.sourceChanged() })
                server = transport; systemOwnsArchive = true
                try jobs.checkRunning(id)
                if UIApplication.shared.applicationState != .active {
                    give()
                    try await acquireForegroundSlot()
                }
                try jobs.checkRunning(id)
                guard transport.claimSystemPrompt() else { throw InstallSessionFailure.transferExpired }
                openSystemConfirmation(transport.installURL)
            }
        } catch {
            if !ended { ended = true; jobs.stopWithError(id, error) }
            closeServerAndRelease()
        }
    }
    private func enterDevicePhase() async throws {
        give(); try await take(.deviceInstall)
        try JobCenter.shared.checkRunning(operationID)
        JobCenter.shared.setCancellation(operationID, handler: nil)
        JobCenter.shared.progress(operationID, stage: "Installing")
    }
    private func acquireForegroundSlot() async throws {
        while true {
            try cancelSignal.check()
            if UIApplication.shared.applicationState == .active {
                try await take(.deviceInstall)
                try cancelSignal.check()
                if UIApplication.shared.applicationState == .active { return }
                give()
                continue
            }
            // Time behind another real device operation is not a wait for
            // user confirmation. Charge only time spent awaiting foreground.
            let now = DispatchTime.now().uptimeNanoseconds
            guard foregroundAllowance > 0 else { throw InstallSessionFailure.transferExpired }
            let deadline = now > UInt64.max - foregroundAllowance ? UInt64.max : now + foregroundAllowance
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                foregroundWait = c
                foregroundDeadline = deadline
                waitingForForeground = true
                foreground = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.presentSystemConfirmation() }
                }
                foregroundTimeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: deadline - now) } catch { return }
                    self?.resolveForeground(.failure(InstallSessionFailure.transferExpired))
                }
                // Close the notification-registration race and process a cancel
                // that arrived while the task was yielding to the main actor.
                if cancelSignal.isCancelled { resolveForeground(.failure(CancellationError())) }
                else { presentSystemConfirmation() }
            }
            let after = DispatchTime.now().uptimeNanoseconds
            foregroundAllowance -= min(foregroundAllowance, after >= now ? after - now : 0)
        }
    }

    private func resolveForeground(_ result: Result<Void, Error>) {
        guard let c = foregroundWait else { return }
        foregroundWait = nil
        waitingForForeground = false
        if let foreground { NotificationCenter.default.removeObserver(foreground); self.foreground = nil }
        foregroundTimeout?.cancel(); foregroundTimeout = nil
        c.resume(with: result)
    }

    // Public action resumes readiness, never bypasses the serialized device
    // lane or the native installation confirmation.
    func presentSystemConfirmation() {
        guard foregroundWait != nil, !ended else { return }
        if DispatchTime.now().uptimeNanoseconds >= foregroundDeadline {
            resolveForeground(.failure(InstallSessionFailure.transferExpired))
        } else if UIApplication.shared.applicationState == .active {
            resolveForeground(.success(()))
        }
    }

    private func openSystemConfirmation(_ url: URL) {
        UIApplication.shared.open(url, options: [:]) { [weak self] accepted in
            Task { @MainActor in
                guard let self, !accepted, !self.ended else { return }
                self.ended = true; JobCenter.shared.stopWithError(self.operationID, InstallSessionFailure.rejectedBySystem)
                self.closeServerAndRelease()
            }
        }
    }
    private func delivered() {
        guard !ended else { return }; ended = true
        JobCenter.shared.handoff(operationID, detail: issueText("The package was delivered to iOS. The final installation result is not confirmed."))
        give()
        // The system may retry HTTP ranges even after full delivery. Keep its leased
        // source until transport expiry instead of deleting it when the UI disappears.
    }
    private func sourceChanged() {
        if !ended {
            ended=true
            JobCenter.shared.interrupt(operationID,message:DiagnosticReason.sourceChanged.summary,reason:.sourceChanged)
        }
        closeServerAndRelease()
    }
    private func expired() {
        if !ended {
            ended = true
            JobCenter.shared.interrupt(operationID, message: DiagnosticReason.transferExpired.summary, reason: .transferExpired)
        }
        closeServerAndRelease()
    }
    private func closeServerAndRelease() {
        resolveForeground(.failure(CancellationError()))
        let transport = server; server = nil; systemOwnsArchive = false
        transport?.close()
        give(); observers.removeAll()
        let staging = archive; archive = nil
        let temporary = self.temporary; self.temporary = nil
        Task.detached(priority: .utility) { staging?.clean(); temporary?.clean() }
        onRelease?(); onRelease = nil
    }
}
