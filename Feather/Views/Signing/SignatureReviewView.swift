import SwiftUI

enum ReviewWords {
    static func t(_ key: String) -> String { NSLocalizedString(key, tableName:"SigningReview", comment:"") }
}

@MainActor final class SignatureReviewGate: ObservableObject {
    @Published var presented: SignatureReview?
    private let consent = SigningConsent()
    func appeared() { consent.appeared() }
    func left() { consent.left() }
    func decide(_ accept: Bool) { consent.decide(accept) }
    func ask(_ report: SignatureReview, cancelled: @escaping @Sendable () -> Bool) async -> Bool {
        await consent.ask(report,cancelled:cancelled) { [weak self] in self?.presented=$0 }
    }
}

struct SignatureReviewSections: View {
    let report: SignatureReview
    private func field(_ key:String, _ v:String?) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(ReviewWords.t(key)).font(.caption).foregroundStyle(.secondary)
            Text(verbatim:v ?? ReviewWords.t("Needs verification")).fixedSize(horizontal:false,vertical:true)
        }.accessibilityElement(children:.combine)
    }
    var body: some View {
        Section {
            if let leaf = report.leaf {
                field("Subject",leaf.subject); field("Issuer",leaf.issuer); field("Serial number",leaf.serial)
                field("SHA-256 fingerprint",leaf.sha256)
                field("Valid from",leaf.start.formatted()); field("Valid until",leaf.end.formatted())
            } else { Text(ReviewWords.t("Unlock the device and check the selected identity.")) }
        } header: { Label(ReviewWords.t("Selected signing certificate"),systemImage:"person.text.rectangle") }
        Section {
            field("Profile name",report.profileName); field("Team name",report.teamName)
            field("Profile type",ReviewWords.t(report.kind)); field("Team ID",report.team)
            field("Authorized App ID",report.grantID); field("Profile expiration",report.expiration?.formatted())
            if let devices = report.devices {
                field("Device scope",ReviewWords.t(report.allDevices ? "Needs verification" : "Listed devices only"))
                field("Provisioned device count",String(devices))
            } else {
                field("Device scope",ReviewWords.t(report.allDevices ? "All devices (declared)" : "No explicit device list"))
            }
            DisclosureGroup(ReviewWords.t("Profile entitlement keys and values")) {
                ForEach(report.profileGrants) { c in
                    VStack(alignment:.leading) {
                        Text(verbatim:c.label).font(.callout)
                        Text(ReviewWords.t(c.note)).font(.footnote)
                        Text(verbatim:c.actual ?? ReviewWords.t("Value withheld or unsupported")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Label(ReviewWords.t("Provisioning profile"),systemImage:"doc.text") }
        Section { ForEach(report.checks, content: row) }
        ForEach(report.targets) { target in
            Section {
                field("Bundle identifier",target.bundleID)
                field("Authorized App ID",report.grantID)
                ForEach(target.checks,content:row)
            } header: { Label(ReviewWords.t(target.main ? "Main app" : "Nested app or extension"),systemImage:target.main ? "app" : "puzzlepiece.extension") }
        }
    }
    private func row(_ c:ReviewCheck) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Label(ReviewWords.t(c.verdict.rawValue),systemImage: c.verdict == .blocked ? "xmark.octagon" : c.verdict == .matches ? "checkmark.circle" : c.verdict == .unsigned ? "doc" : "questionmark.circle")
                .font(.subheadline.weight(.semibold))
            Text(ReviewWords.t(c.label))
            if let description=ReviewClaims.descriptions[c.label],description != c.note { Text(ReviewWords.t(description)).font(.footnote) }
            Text(ReviewWords.t(c.note)).font(.footnote).foregroundStyle(.secondary)
            if c.requiresExternalEntitlementReview {
                Text(ReviewWords.t("Use the original project in Xcode to verify and preserve the target’s entitlements before signing.")).font(.footnote)
            }
            if let actual=c.actual { Text(verbatim:actual).font(.caption) }
        }.accessibilityElement(children:.combine)
    }
}

struct SignatureReviewSheet: View {
    let report: SignatureReview
    let choose: (Bool)->Void
    var body: some View {
        NavigationStack {
            Form {
                Section { Text(ReviewWords.t("This is a local comparison, not an Apple trust or installation verdict.")) }
                SignatureReviewSections(report:report)
            }
            .navigationTitle(ReviewWords.t("Review signing permissions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button(ReviewWords.t("Close review")) { choose(false) } } }
            .safeAreaInset(edge:.bottom) {
                Button { choose(true) } label: { Label(ReviewWords.t("Confirm signing"),systemImage:"signature").frame(maxWidth:.infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!report.permitsConfirmation)
                    .padding().background(.regularMaterial)
            }
        }
        .showingJobProgress()
    }
}
