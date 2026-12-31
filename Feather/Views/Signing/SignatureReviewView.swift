import SwiftUI

enum ReviewWords {
    static func t(_ key: String) -> String { NSLocalizedString(key, tableName:"SigningReview", comment:"") }
}

@MainActor final class SignatureReviewGate: ObservableObject {
    @Published var presented: SignatureReview?
    @Published private(set) var delivery: ReviewRestartState.Request?
    private let consent = SigningConsent()
    private var cycle = ReviewRestartState()
    var canBegin:Bool { cycle.canBegin }
    func recovering(_ id:UUID)->Bool { cycle.attempt==id && cycle.recoveryRequested }
    func appeared() { cycle.appeared(); consent.appeared() }
    func left() { cycle.left(); consent.left(); delivery=nil }
    func begin(identity:SigningReviewIdentity?) -> UUID? { cycle.begin(identity:identity) }
    func ended(_ id:UUID,cancelled:Bool) {
        cycle.ended(id,wasCancellation:cancelled); delivery=cycle.delivery
    }
    func sheetDismissed() {
        guard presented == nil, let id=cycle.sheet else { return }
        consent.decide(false,for:id) // swipe, not approval; cannot affect a new generation
        cycle.dismissed(id); delivery=cycle.delivery
    }
    func choose(_ approve:Bool, report:UUID) { consent.decide(approve,for:report) }
    func recover(_ action:ReviewRestartState.Action, report:UUID) {
        guard let current=presented, current.id==report, !current.permitsConfirmation,
              action != .restoreCredential || current.canOfferMissingCredentialRecovery,
              cycle.request(action,report:report) else { return }
        consent.decide(false,for:report)
    }
    func take(_ request:ReviewRestartState.Request, selected:SigningReviewIdentity?) -> ReviewRestartState.Action? {
        let action=cycle.take(request,selected:selected); delivery=cycle.delivery; return action
    }
    func ask(_ report: SignatureReview, for generation:UUID, cancelled: @escaping @Sendable () -> Bool) async -> Bool {
        guard cycle.attempt==generation else { return false }
        let accepted=await consent.ask(report,cancelled:cancelled) { [weak self] current in
            guard let self else { return }
            if let current, !self.cycle.present(current.id,for:generation) {
                self.consent.decide(false,for:current.id); return
            }
            self.presented=current
        }
        if cancelled() || Task.isCancelled { cycle.discardRecovery(for:generation); return false }
        return accepted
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
            } else if let evidence=report.checks.first(where: { $0.label == "Certificate dates" }) {
                Text(ReviewWords.t(evidence.note))
            } else { Text(ReviewWords.t("A required signing check is incomplete.")) }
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
    let recover: (ReviewRestartState.Action)->Void

    @ViewBuilder private var blockingSummary:some View {
        if !report.permitsConfirmation {
            Section {
                let items = report.checks.filter(\.preventsSigning)
                let targets = report.targets.filter { $0.checks.contains(where: \.preventsSigning) }
                if items.isEmpty && targets.isEmpty {
                    Text(ReviewWords.t("A required signing check is incomplete."))
                }
                ForEach(items) { item in
                    VStack(alignment:.leading) {
                        Text(ReviewWords.t(item.label)).font(.subheadline.bold())
                        Text(ReviewWords.t(item.note)).font(.footnote)
                    }.accessibilityElement(children:.combine)
                }
                ForEach(targets) { target in
                    VStack(alignment:.leading) {
                        Text(verbatim:target.bundleID ?? ReviewWords.t("Needs verification")).font(.subheadline.bold())
                        ForEach(target.checks.filter(\.preventsSigning)) { item in
                            Text(ReviewWords.t(item.label)).font(.footnote)
                        }
                    }.accessibilityElement(children:.combine)
                }
                Button { recover(.checkAgain) } label: {
                    Label(ReviewWords.t("Check again"),systemImage:"arrow.clockwise")
                }.accessibilityIdentifier("signingReview.checkAgain")
                if report.canOfferMissingCredentialRecovery {
                    Button { recover(.restoreCredential) } label: {
                        Label(ReviewWords.t("Restore saved password"), systemImage:"key")
                    }.accessibilityIdentifier("signingReview.restoreCredential")
                }
                Button { recover(.chooseAnotherIdentity) } label: {
                    Label(ReviewWords.t("Choose another identity"),systemImage:"person.2")
                }.accessibilityIdentifier("signingReview.chooseIdentity")
            } header: { Text(ReviewWords.t("Why signing is unavailable")) }
              footer: { Text(ReviewWords.t("Checking again starts a new review. It does not sign the app.")) }
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                blockingSummary
                Section { Text(ReviewWords.t("This is a local comparison, not an Apple trust or installation verdict.")) }
                SignatureReviewSections(report:report)
            }
            .navigationTitle(ReviewWords.t("Review signing permissions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button(ReviewWords.t("Close review")) { choose(false) } } }
            .safeAreaInset(edge:.bottom) {
                Button { choose(true) } label: { Label(ReviewWords.t("Confirm signing"),systemImage:"signature").frame(maxWidth:.infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!report.permitsConfirmation)
                    .accessibilityIdentifier("signingReview.confirm")
                    .padding().background(.regularMaterial)
            }
        }
        .showingJobProgress()
    }
}
