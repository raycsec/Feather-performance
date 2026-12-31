import SwiftUI
import NimbleViews

struct CertificatesInfoView: View {
    @State private var report: SignatureReview?
    @State private var refresh = UUID()
    @State private var repairRequest: SigningCredentialRepairRequest?
    var cert: CertificatePair
    var body: some View {
        NBNavigationView(cert.nickname ?? ReviewWords.t("Selected signing certificate"),displayMode:.inline) {
            Form {
                if let report { SignatureReviewSections(report:report) }
                else { ProgressView() }
                if report?.canOfferMissingCredentialRecovery == true, let key=cert.reviewSelectionKey {
                    Button { repairRequest = .init(identity:key) } label: {
                        Label(ReviewWords.t("Restore saved password"),systemImage:"key")
                    }.accessibilityIdentifier("certificateInfo.restoreCredential")
                }
                Button { refresh=UUID() } label: {
                    Label(ReviewWords.t("Check again"),systemImage:"arrow.clockwise")
                }.accessibilityIdentifier("certificateInfo.checkAgain")
                if cert.revoked {
                    Label(ReviewWords.t("Previously flagged; verify with your developer account."),systemImage:"exclamationmark.triangle")
                }
            }
            .toolbar { NBToolbarButton(role:.close) }
        }.modifier(SigningCredentialRepairPresenter(request:$repairRequest,selected:{ cert }) { _ in refresh=UUID() })
        .onChange(of:cert.objectID) { _ in refresh=UUID() }
        .task(id:refresh) {
            let generation=refresh, original=cert.objectID
            report=nil
            let store = Storage.shared
            let profile=store.getFile(.provision,from:cert), key=store.getFile(.certificate,from:cert)
            let credential=store.reviewCredential(cert)
            let flagged=cert.revoked, expired=cert.expiration.map { $0 <= Date() } ?? false
            let result = await Task.detached(priority:.utility) {
                PublicSigningInputs.inspect(profile,key:key,credential:credential).preliminary(savedFlag:flagged,storedExpired:expired)
            }.value
            if !Task.isCancelled && refresh==generation && cert.objectID==original { report=result }
        }
    }
}
