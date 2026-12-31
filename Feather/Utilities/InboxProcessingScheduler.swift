// One optional OS-scheduled import. This handler has no path/URL parameters, identity,
// signing options, device selection or authority to show system confirmation.
#if os(iOS) && !targetEnvironment(macCatalyst)
import BackgroundTasks
import UIKit

@MainActor
final class InboxProcessingScheduler {
    static let shared = InboxProcessingScheduler()
    private let identifier = (Bundle.main.bundleIdentifier ?? "Feather") + ".inbox.processing"
    private var attemptedRegistration = false
    private var registered = false
    private var pending = false
    private var active: BGProcessingTask?
    private var consumer: UUID?
    private var protectionObserver: NSObjectProtocol?

    // Static BGProcessing handlers, unlike continued processing, register by end of launch.
    func register() {
        guard !attemptedRegistration else { return }
        attemptedRegistration = true
        protectionObserver = NotificationCenter.default.addObserver(forName:UIApplication.protectedDataWillBecomeUnavailableNotification,
            object:nil, queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let grant = self.active else { return }
                    self.stop(grant, reason:.inboxUnavailable)
                }
            }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier:identifier, using:.main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let grant = task as? BGProcessingTask else {
                    task.setTaskCompleted(success:false); return
                }
                self.run(grant)
            }
        }
    }

    func request() {
        guard registered, !pending else { return }
        let request = BGProcessingTaskRequest(identifier:identifier)
        request.requiresNetworkConnectivity = false // Already received; no retry GET.
        request.requiresExternalPower = false
        do { try BGTaskScheduler.shared.submit(request); pending = true }
        catch { /* Not a grant. Leave durable receipt available on next foreground. */ }
    }

    private func run(_ grant: BGProcessingTask) {
        pending = false
        guard active == nil else { grant.setTaskCompleted(success:false); return }
        active = grant
        grant.expirationHandler = { [weak self, weak grant] in
            Task { @MainActor in
                guard let self, let grant, self.active === grant else { return }
                self.stop(grant, reason:.backgroundTimeExpired)
            }
        }
        Task {
            let jobs = JobCenter.shared
            guard UIApplication.shared.isProtectedDataAvailable, jobs.reconcileJournalAfterUnlock(),
                  let scan = try? await Task.detached(priority:.utility, operation: { try DownloadInbox.shared.scan() }).value
                else { finish(grant, success:false); return }
            // Cancellation during the filesystem scan must not start a worker or redeem a receipt.
            guard active === grant else { return }
            DownloadManager.shared.observeExpiredInbox(scan.expiredGenerations)
            let candidates = scan.ready.filter { receipt in
                receipt.publication == nil && jobs.jobs.contains { row in
                    row.id == receipt.identity.jobID && row.canBeginInbox(.scheduled, generation:receipt.generation ?? 0)
                }
            }.sorted { $0.received < $1.received }
            guard let item = candidates.first else { finish(grant, success:true); return }
            guard DownloadManager.shared.begin(item, trigger:.scheduled, completion:{ [weak self] ok in
                self?.finish(grant, success:ok)
            }) else { finish(grant, success:false); return }
            consumer = item.identity.jobID
            if candidates.count > 1 { request() } // One consumer per grant, no recurring poll.
        }
    }

    private func stop(_ grant: BGProcessingTask, reason: DiagnosticReason) {
        guard active === grant else { return }
        if let id = consumer { JobCenter.shared.interrupt(id, message:reason.summary, reason:reason) }
        finish(grant, success:false)
    }

    private func finish(_ grant: BGProcessingTask, success: Bool) {
        guard active === grant else { return }
        grant.expirationHandler = nil; active = nil; consumer = nil
        grant.setTaskCompleted(success:success)
    }
}
#endif
