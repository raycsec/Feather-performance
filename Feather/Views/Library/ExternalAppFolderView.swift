import SwiftUI
import UniformTypeIdentifiers
import CoreData
import NimbleViews

/// Separate single-selection route; the multi-archive picker and its generic data
/// sniffing never gain directory authority. Nothing starts on sheet presentation.
struct ExternalAppFolderView: View {
    let initialURL: URL?
    init(initialURL: URL? = nil) { self.initialURL = initialURL }
    @State private var consumedInitial = false
    @Environment(\.dismiss) private var dismiss
    @FetchRequest(entity:CertificatePair.entity(),sortDescriptors:[NSSortDescriptor(keyPath:\CertificatePair.date,ascending:false)])
    private var certificates: FetchedResults<CertificatePair>
    @State private var selectedIdentity: SigningReviewIdentity?
    @State private var selectedCert = UserDefaults.standard.integer(forKey:"feather.selectedCert")
    @StateObject private var reviewGate = SignatureReviewGate()
    @State private var choosingCertificate=false
    @State private var repairRequest:SigningCredentialRepairRequest?
    @State private var selection: ExternalAppSelection?
    @State private var opening: Task<Void,Never>?
    @State private var busy=false
    @State private var picking=false
    @State private var allowCopy=false
    @State private var virtualOTA=false
    @AppStorage("Feather.installationMethod") private var installationMethod=0
    @State private var message: String?
    @State private var issue: JobIssue?
    @State private var staged: (UInt64,UInt64)?
    private static let types: [UTType] = [.applicationBundle, .package, .folder]
    private var certificate: CertificatePair? {
        if let selectedIdentity { return certificates.first { $0.reviewSelectionKey==selectedIdentity } }
        return certificates.indices.contains(selectedCert) ? certificates[selectedCert] : nil
    }
    private func t(_ key:String)->String { ExternalAppWords.t(key) }
    private enum Action { case save, existing, sign }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picking=true } label: {
                        Label(t(selection == nil ? "Choose an app folder" : "Choose again"),systemImage:"folder")
                    }
                    if let selection {
                        Text(verbatim:selection.inspection.name).font(.headline)
                        Text(verbatim:selection.inspection.identifier)
                        Text(verbatim:ByteCountFormatter.string(fromByteCount:selection.inspection.logicalBytes,countStyle:.file))
                        Button(t("Forget selection"),role:.destructive) { forget() }
                    }
                } footer: { Text(verbatim:t("The selected folder must be an .app or contain exactly one .app.")) }
                .disabled(busy)
                if let selection {
                    Section {
                        Button(t("Import to library")) { run(.save) }
                    }.disabled(busy)
                    Section {
                        if installationMethod != 1 {
                            Toggle(t("Experimental: stream without a temporary IPA (local OTA only)"),isOn:$virtualOTA)
                        }
                        if selection.inspection.signatureCandidate {
                            Button(.localized("Install with existing signature")) { run(.existing) }
                        }
                        NavigationLink { CertificatesView(selectedCert:$selectedCert,selectedIdentity:$selectedIdentity) } label: {
                            if let certificate { CertificatesCellView(cert:certificate) }
                            else { Label(.localized("Choose or import a signing identity"),systemImage:"checkmark.seal") }
                        }
                        Toggle(t("Allow a temporary full copy if cloning is unavailable"),isOn:$allowCopy)
                        Button(t("Sign with my identity")) { run(.sign) }.disabled(certificate == nil)
                    } header: { Text(verbatim:t("Use once")) } footer: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(verbatim:t("Use only an app you own or have permission to sign."))
                            if virtualOTA && installationMethod != 1 {
                                Text(verbatim:t("Keep the source connected. If streaming is unsupported, turn it off to create a temporary IPA. iOS still needs installation space."))
                            }
                            Text(verbatim:t("The original folder stays read-only. Temporary output may require additional space."))
                        }
                    }.disabled(busy)
                }
                if opening != nil {
                    HStack { ProgressView(); Text(verbatim:t("Preparing app folder")) }
                    Button(.localized("Cancel"),role:.cancel) { opening?.cancel() }
                }
                if let staged {
                    LabeledContent(t("Cloned bytes"),value:ByteCountFormatter.string(fromByteCount:Int64(clamping:staged.0),countStyle:.file))
                    LabeledContent(t("Copied bytes"),value:ByteCountFormatter.string(fromByteCount:Int64(clamping:staged.1),countStyle:.file))
                }
                if let issue { JobIssueView(issue:issue) }
                if let message { Text(verbatim:message) }
            }
            .navigationTitle(t("App folder in Files"))
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button(.localized("Close")) { dismiss() } } }
            #if targetEnvironment(macCatalyst)
            .fileImporter(isPresented:$picking,allowedContentTypes:Self.types,allowsMultipleSelection:false) { result in
                if case .success(let urls)=result, urls.count == 1 { choose(urls[0]) }
            }
            #else
            .sheet(isPresented:$picking) {
                FileImporterRepresentableView(allowedContentTypes:Self.types,allowsMultipleSelection:false,asCopy:false) { urls in
                    picking=false; if urls.count==1 { choose(urls[0]) }
                }.ignoresSafeArea()
            }
            #endif
        }
        .sheet(item:$reviewGate.presented,onDismiss:{ reviewGate.sheetDismissed() }) { report in
            SignatureReviewSheet(report:report, choose:{ reviewGate.choose($0,report:report.id) },
                                 recover:{ reviewGate.recover($0,report:report.id) })
        }
        .sheet(isPresented:$choosingCertificate) {
            NavigationStack {
                CertificatesView(selectedCert:$selectedCert,selectedIdentity:$selectedIdentity)
                    .toolbar { ToolbarItem(placement:.confirmationAction) { Button(TaskWords.text("Done")) { choosingCertificate=false } } }
            }
            .showingJobProgress()
        }
        .modifier(SigningCredentialRepairPresenter(request:$repairRequest,selected:{ certificate }) { key in
            Task { @MainActor in
                guard reviewGate.canBegin, !busy, certificate?.reviewSelectionKey == key else { return }
                run(.sign)
            }
        })
        .onChange(of:reviewGate.delivery) { request in
            guard let request else { return }
            Task { @MainActor in
                guard let action=reviewGate.take(request,selected:certificate?.reviewSelectionKey), !busy else { return }
                switch action {
                case .checkAgain: run(.sign)
                case .chooseAnotherIdentity: choosingCertificate=true
                case .restoreCredential:
                    if let key=certificate?.reviewSelectionKey { repairRequest = .init(identity:key) }
                }
            }
        }
        .onAppear {
            reviewGate.appeared()
            if selectedIdentity == nil { selectedIdentity=certificate?.reviewSelectionKey }
            if let initialURL, !consumedInitial {
                consumedInitial = true
                choose(initialURL) // inspect only, never auto-commit or sign
            }
        }
        .onDisappear { opening?.cancel(); reviewGate.left() }
    }

    private func forget() { selection=nil; message=nil; issue=nil; allowCopy=false; virtualOTA=false; staged=nil }
    private func failed(_ error:Error) {
        busy=false
        if error is CancellationError {return}
        if let local=error as? ExternalAppError {
            // A direct-install eligibility failure does not invalidate the selected developer build.
            if local != .directSigningMaterials { selection=nil; allowCopy=false; virtualOTA=false }
            message=local.errorDescription; return
        }
        let classified=JobIssue.safe(error)
        if [.sourceChanged,.accessDenied,.fileMissing,.notReadable,.providerUnavailable,.providerAuthentication].contains(classified.reason) {
            selection=nil; allowCopy=false; virtualOTA=false; message=t("The folder changed or access expired. Choose it again.")
        }
        issue=classified
    }
    private func choose(_ url:URL) {
        guard !busy else {return}
        forget(); busy=true
        opening=Task { @MainActor in
            defer { opening=nil; busy=false }
            do { let item=try await ExternalAppSelection.pick(url); try Task.checkCancellation(); selection=item }
            catch { failed(error) }
        }
    }
    private func run(_ action:Action) {
        guard !busy, let item=selection else {return}
        let streamed=virtualOTA && installationMethod != 1
        let chosen = action == .sign ? certificate : nil
        guard action != .sign || chosen != nil else {return}
        let reviewID = action == .sign ? reviewGate.begin(identity:chosen?.reviewSelectionKey) : nil
        guard action != .sign || reviewID != nil else {return}
        busy=true; message=nil; issue=nil; staged=nil
        opening=Task { @MainActor in
            defer { opening=nil }
            do {
                let source=try await item.reopen()
                try Task.checkCancellation()
                switch action {
                case .save:
                    ExternalAppImport.run(source) { result in
                        busy=false
                        switch result {case .success: forget(); message=t("App imported"); case .failure(let error): failed(error)}
                    }
                case .existing,.sign:
                    ExternalRun.start(source:source,certificate:chosen,allowCopyFallback:allowCopy,virtualOTA:streamed,review:{ report, stop in
                        guard let reviewID else { return false }
                        return await reviewGate.ask(report,for:reviewID,cancelled:stop)
                    },stageResult:{ cloned,copied in staged=(cloned,copied) }) { result in
                        busy=false
                        switch result {
                        case .failure(let error):
                            let cancelled=JobIssue.safe(error).reason == .userCancelled
                            let intentional=reviewID.map { reviewGate.recovering($0) } ?? false
                            if !(cancelled && intentional) { failed(error) }
                            if let reviewID { reviewGate.ended(reviewID,cancelled:cancelled) }
                        case .success:
                            if let reviewID { reviewGate.ended(reviewID,cancelled:false) }
                            selection=nil; allowCopy=false; virtualOTA=false; message=t(streamed ? "Streaming package ready (installation not confirmed)" : "Temporary IPA ready")
                        }
                    }
                }
            } catch {
                if let reviewID { reviewGate.ended(reviewID,cancelled:false) }
                failed(error)
            }
        }
    }
}
