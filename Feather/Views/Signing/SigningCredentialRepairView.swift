import SwiftUI

struct SigningCredentialRepairRequest: Identifiable {
    let id = UUID()
    let identity: SigningReviewIdentity
}

/// Presents only the exact current row. Never substitute a row because a
/// FetchedResults index, nickname, or shared material UUID happens to match.
struct SigningCredentialRepairPresenter: ViewModifier {
    @Binding var request: SigningCredentialRepairRequest?
    let selected: @MainActor () -> CertificatePair?
    let didRestore: (SigningReviewIdentity) -> Void
    @State private var saved: SigningReviewIdentity?

    func body(content:Content) -> some View {
        content.sheet(item:$request,onDismiss:{
            let done=saved; saved=nil
            if let done, selected()?.reviewSelectionKey==done { didRestore(done) }
        }) { request in
            NavigationStack {
                if let selected=selected(), selected.reviewSelectionKey==request.identity {
                    SigningCredentialRepairForm(save:{ supplied,explicitlyEmpty in
                        guard selected.reviewSelectionKey==request.identity else { throw SigningIdentityProblem.selectionChanged }
                        try await Storage.shared.restoreMissingReviewCredential(selected,password:supplied,confirmEmpty:explicitlyEmpty,whileSelected:{
                            self.request?.id==request.id && self.selected()?.reviewSelectionKey==request.identity
                        })
                        guard selected.reviewSelectionKey==request.identity else { throw SigningIdentityProblem.selectionChanged }
                    }, didSave:{
                        saved=request.identity; self.request=nil
                    })
                } else {
                    Text(verbatim:DiagnosticReason.signingReviewChanged.summary)
                        .toolbar { ToolbarItem(placement:.cancellationAction) {
                            Button(ReviewWords.t("Close review")) { self.request=nil }
                        } }
                }
            }
            .showingJobProgress()
        }
    }
}
