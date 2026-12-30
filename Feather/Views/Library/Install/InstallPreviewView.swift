import SwiftUI
import IDeviceSwift

/// Reopening the same job reattaches this sheet; dismissing it does not cancel work.
struct InstallPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var session: InstallSession?
    var app: AppInfoPresentable
    var isSharing = false
    var body: some View {
        Group {
            if let session { InstallSessionCard(session: session) }
            else { ProgressView() }
        }
        .padding()
        .onAppear {
            if session == nil { session = InstallCoordinator.shared.session(for: app, export: isSharing) }
        }
    }
}

private struct InstallSessionCard: View {
    @ObservedObject var session: InstallSession
    @ObservedObject private var jobs = JobCenter.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                InstallProgressView(app: session.app, viewModel: session.model, jobID: session.operationID)
                if let error = session.errorMessage { Text(verbatim: error).font(.caption).foregroundStyle(.secondary) }
                if session.waitingForForeground {
                    Button("Continue installation") { session.presentSystemConfirmation() }
                }
                if let exported = session.exportedFile { ShareLink(item: exported) }
                if jobs.canCancel(session.operationID) {
                    Button("Cancel", role: .destructive) { jobs.cancel(session.operationID) }
                }
                Button("Close") { dismiss() }
            }
        }
    }
}
