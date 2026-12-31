import SwiftUI

/// The password is typed only on this device. Only an explicit empty-password
/// choice authorizes an empty string; a blank field alone is not a credential.
struct SigningCredentialRepairForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    let save: @MainActor (String, Bool) async throws -> Void
    let didSave: ()->Void
    @State private var password=""
    @State private var useEmpty=false
    @State private var working=false
    @State private var operation: UUID?
    @State private var task: Task<Void,Never>?
    @State private var failure:String?

    var body:some View {
        Form {
            Section {
                SecureField(NSLocalizedString("Enter Password",comment:""),text:$password)
                    .textContentType(.password).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().privacySensitive()
                    .disabled(working || useEmpty)
                    .accessibilityIdentifier("signingReview.password")
                Toggle(ReviewWords.t("This identity uses an empty password"),isOn:$useEmpty)
                    .disabled(working)
                    .onChange(of:useEmpty) { value in if value { password="" } }
                    .accessibilityIdentifier("signingReview.explicitEmpty")
            } footer:{ Text(ReviewWords.t("Restores only the missing password for this entry. It does not sign an app.")) }
            if let failure { Text(verbatim:failure) }
            if working { ProgressView() }
            Button(ReviewWords.t("Restore and check again")) { submit() }
                .disabled(!canSubmit)
                .accessibilityIdentifier("signingReview.saveCredential")
        }
        .navigationTitle(ReviewWords.t("Restore saved password"))
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(working)
        .toolbar { ToolbarItem(placement:.cancellationAction) {
            Button(NSLocalizedString("Cancel",comment:"")) { invalidate(); dismiss() }
        } }
        .onDisappear { invalidate() }
        .onChange(of:scene) { phase in if phase != .active { invalidate() } }
    }
    private var canSubmit:Bool {
        ReviewPasswordEntry.permitsSubmit(fieldEmpty:password.isEmpty,choseEmpty:useEmpty,active:scene == .active,inFlight:working)
    }
    private func invalidate() {
        password=""; useEmpty=false
        operation=nil; task?.cancel(); task=nil; working=false
    }
    private func submit() {
        guard canSubmit else { return }
        let explicitlyEmpty=useEmpty, supplied=useEmpty ? "" : password
        password=""; useEmpty=false; working=true; failure=nil
        let token=UUID(); operation=token
        task=Task { @MainActor in
            defer { if operation==token { working=false; operation=nil; task=nil } }
            do {
                try Task.checkCancellation()
                try await save(supplied,explicitlyEmpty)
                guard operation==token, scene == .active, !Task.isCancelled else { return }
                didSave()
            } catch {
                guard operation==token, scene == .active, !Task.isCancelled else { return }
                if let issue=error as? SigningIdentityProblem { failure=issue.displayText(using:ReviewWords.t) }
                else { failure=ReviewWords.t("A required signing check is incomplete.") }
            }
        }
    }
}
