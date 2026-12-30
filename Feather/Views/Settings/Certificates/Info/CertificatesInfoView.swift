import SwiftUI
import NimbleViews

struct CertificatesInfoView: View {
    @State private var report: SignatureReview?
    var cert: CertificatePair
    var body: some View {
        NBNavigationView(cert.nickname ?? ReviewWords.t("Selected signing certificate"),displayMode:.inline) {
            Form {
                if let report { SignatureReviewSections(report:report) }
                else { ProgressView() }
                if cert.revoked {
                    Label(ReviewWords.t("Previously flagged; verify with your developer account."),systemImage:"exclamationmark.triangle")
                }
            }
            .toolbar { NBToolbarButton(role:.close) }
        }.task(id:cert.objectID) {
            let store = Storage.shared
            let profile=store.getFile(.provision,from:cert), key=store.getFile(.certificate,from:cert)
            let password=try? store.certificatePassword(cert)
            let result = await Task.detached(priority:.utility) {
                PublicSigningInputs.inspect(profile,key:key,password:password).summary()
            }.value
            if !Task.isCancelled { report=result }
        }
    }
}
