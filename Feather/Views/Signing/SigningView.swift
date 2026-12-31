//
//  SigningView.swift
//  Feather
//
//  Created by samara on 14.04.2025.
//

import SwiftUI
import PhotosUI
import NimbleViews

// MARK: - View
struct SigningView: View {
	@Environment(\.dismiss) var dismiss
	@StateObject private var _optionsManager = OptionsManager.shared
	
	@State private var _temporaryOptions: Options = OptionsManager.shared.options
	@State private var _temporaryCertificate: Int
    @State private var selectedIdentity:SigningReviewIdentity?
	@State private var _isAltPickerPresenting = false
	@State private var _isFilePickerPresenting = false
	@State private var _isImagePickerPresenting = false
	@State private var _isSigning = false
	@State private var issue: JobIssue?
	@StateObject private var reviewGate = SignatureReviewGate()
    @State private var choosingCertificate=false
    @State private var repairRequest:SigningCredentialRepairRequest?
	@State private var _selectedPhoto: PhotosPickerItem? = nil
	@State var appIcon: UIImage?
	
	// MARK: Fetch
	@FetchRequest(
		entity: CertificatePair.entity(),
		sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)],
		animation: .snappy
	) private var certificates: FetchedResults<CertificatePair>
	
	private func _selectedCert() -> CertificatePair? {
		if let selectedIdentity { return certificates.first { $0.reviewSelectionKey==selectedIdentity } }
		guard certificates.indices.contains(_temporaryCertificate) else { return nil }
		return certificates[_temporaryCertificate]
	}
	
	var app: AppInfoPresentable
	let routeID:UUID?
	let onInstallAfterSigning: (String) -> Void
	
	init(app: AppInfoPresentable, routeID: UUID? = nil, onInstallAfterSigning: @escaping (String) -> Void) {
		self.routeID=routeID
		self.onInstallAfterSigning = onInstallAfterSigning
		self.app = app
		let storedCert = UserDefaults.standard.integer(forKey: "feather.selectedCert")
		__temporaryCertificate = State(initialValue: storedCert)
	}
		
	// MARK: Body
	var body: some View {
		NBNavigationView("", displayMode: .inline) {
			Form {
				if let issue { JobIssueView(issue: issue) }
				_customizationOptions(for: app)
				_cert()
				_customizationProperties()
				
            }
            .safeAreaInset(edge: .bottom) {
                Button { _start() } label: {
                    Label(ReviewWords.t("Review signing permissions"), systemImage:"signature").frame(maxWidth:.infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(_isSigning)
                .padding().background(.regularMaterial)
            }

			.toolbar {
				NBToolbarButton(role: .dismiss)
				ToolbarItem(placement: .principal) {
					Image("Glyph")
						.resizable()
						.scaledToFit()
						.frame(height: 38)
				}
				NBToolbarButton(
					.localized("Reset"),
					style: .text,
					placement: .topBarTrailing
				) {
					_temporaryOptions = OptionsManager.shared.options
					appIcon = nil
				}
			}
			.sheet(isPresented: $_isAltPickerPresenting) {
				SigningAlternativeIconView(app: app, appIcon: $appIcon, isModifing: .constant(true))
					.showingJobProgress()
			}
			.sheet(isPresented: $_isFilePickerPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes:  [.image],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self.appIcon = UIImage.fromFile(selectedFileURL)?.resizeToSquare()
					}
				)
				.ignoresSafeArea()
			}
			.photosPicker(isPresented: $_isImagePickerPresenting, selection: $_selectedPhoto)
			.onChange(of: _selectedPhoto) { newValue in
				guard let newValue else { return }
				
				Task {
					if let data = try? await newValue.loadTransferable(type: Data.self),
					   let image = UIImage(data: data)?.resizeToSquare() {
						appIcon = image
					}
				}
			}
			.disabled(_isSigning)
			.animation(.smooth, value: _isSigning)
		}
        .sheet(item:$reviewGate.presented, onDismiss:{ reviewGate.sheetDismissed() }) { report in
            SignatureReviewSheet(report:report, choose:{ reviewGate.choose($0,report:report.id) },
                                 recover:{ reviewGate.recover($0,report:report.id) })
        }
        .sheet(isPresented:$choosingCertificate) {
            NavigationStack {
                CertificatesView(selectedCert:$_temporaryCertificate,selectedIdentity:$selectedIdentity)
                    .toolbar { ToolbarItem(placement:.confirmationAction) { Button(TaskWords.text("Done")) { choosingCertificate=false } } }
            }
            .showingJobProgress()
        }
        .modifier(SigningCredentialRepairPresenter(request:$repairRequest,selected:{ _selectedCert() }) { key in
            Task { @MainActor in
                guard reviewGate.canBegin, !_isSigning, _selectedCert()?.reviewSelectionKey == key else { return }
                _start()
            }
        })
        .onChange(of:reviewGate.delivery) { request in
            guard let request else { return }
            // Defer one MainActor turn: the old worker has returned, including any synchronous cleanup.
            Task { @MainActor in
                guard let action=reviewGate.take(request,selected:_selectedCert()?.reviewSelectionKey), !_isSigning else { return }
                switch action {
                case .checkAgain: _start()
                case .chooseAnotherIdentity: choosingCertificate=true
                case .restoreCredential:
                    if let key=_selectedCert()?.reviewSelectionKey { repairRequest = .init(identity:key) }
                }
            }
        }
        .onDisappear { reviewGate.left() }
		.onAppear {
            reviewGate.appeared()
            if selectedIdentity == nil { selectedIdentity=_selectedCert()?.reviewSelectionKey }
			if
				let currentBundleId = app.identifier,
				let newBundleId = _temporaryOptions.identifiers[currentBundleId]
			{
				_temporaryOptions.appIdentifier = newBundleId
			}
			
			if
				let currentName = app.name,
				let newName = _temporaryOptions.displayNames[currentName]
			{
				_temporaryOptions.appName = newName
			}
		}
	}
}

// MARK: - Extension: View
extension SigningView {
	@ViewBuilder
	private func _customizationOptions(for app: AppInfoPresentable) -> some View {
		NBSection(.localized("Customization")) {
			Menu {
				Button(.localized("Select Alternative Icon"), systemImage: "app.dashed") { _isAltPickerPresenting = true }
				Button(.localized("Choose from Files"), systemImage: "folder") { _isFilePickerPresenting = true }
				Button(.localized("Choose from Photos"), systemImage: "photo") { _isImagePickerPresenting = true }
			} label: {
				if let icon = appIcon {
					Image(uiImage: icon)
						.appIconStyle()
				} else {
					FRAppIconView(app: app, size: 56)
				}
			}
			
			_infoCell(.localized("Name"), desc: _temporaryOptions.appName ?? app.name) {
				SigningPropertiesView(
					title: .localized("Name"),
					initialValue: _temporaryOptions.appName ?? (app.name ?? ""),
					bindingValue: $_temporaryOptions.appName
				)
			}
			_infoCell(.localized("Identifier"), desc: _temporaryOptions.appIdentifier ?? app.identifier) {
				SigningPropertiesView(
					title: .localized("Identifier"),
					initialValue: _temporaryOptions.appIdentifier ?? (app.identifier ?? ""),
					bindingValue: $_temporaryOptions.appIdentifier
				)
			}
			_infoCell(.localized("Version"), desc: _temporaryOptions.appVersion ?? app.version) {
				SigningPropertiesView(
					title: .localized("Version"),
					initialValue: _temporaryOptions.appVersion ?? (app.version ?? ""),
					bindingValue: $_temporaryOptions.appVersion
				)
			}
		}
	}
	
	@ViewBuilder
	private func _cert() -> some View {
		NBSection(.localized("Signing")) {
			if let cert = _selectedCert() {
				NavigationLink {
					CertificatesView(selectedCert: $_temporaryCertificate,selectedIdentity:$selectedIdentity)
				} label: {
					CertificatesCellView(
						cert: cert
					)
				}
			} else {
				NavigationLink(destination: CertificatesView(selectedCert: $_temporaryCertificate,selectedIdentity:$selectedIdentity)) {
					Label(.localized("Choose or import a signing identity"), systemImage: "checkmark.seal")
				}
			}
		}
	}
	
	@ViewBuilder
	private func _customizationProperties() -> some View {
		NBSection(.localized("Advanced")) {
			NavigationLink(.localized("Properties")) {
				Form { SigningOptionsView(
					options: $_temporaryOptions,
					temporaryOptions: _optionsManager.options
				)}
				.navigationTitle(.localized("Properties"))
			}
		}
	}
	
	@ViewBuilder
	private func _infoCell<V: View>(_ title: String, desc: String?, @ViewBuilder destination: () -> V) -> some View {
		NavigationLink {
			destination()
		} label: {
			LabeledContent(title) {
				Text(desc ?? .localized("Unknown"))
			}
		}
	}
}

// MARK: - Extension: View (import)
extension SigningView {
	private func _start() {
		guard
			_selectedCert() != nil
		else {
			UIAlertController.showAlertWithOk(
				title: .localized("No Certificate"),
				message: .localized("Please go to settings and import a valid certificate"),
				isCancel: true
			)
			return
		}

		guard !_isSigning, reviewGate.canBegin else { return }
		let attempt:RouteAttempt
		do {
			if let routeID {
				guard let imported=app.uuid.flatMap(UUID.init(uuidString:)) else { throw RouteProblem.unexpected }
				// This checkpoint is the explicit confirmation boundary. Nothing persists the chosen key or options.
				attempt=try SigningRoutes.shared.userConfirmed(routeID,imported:imported)
			} else { attempt=RouteAttempt() }
		} catch {
			UIAlertController.showAlertWithOk(title:.localized("Error"),message:RouteWords.text("Cannot confirm this route. Reopen its exact library item and check storage."),isCancel:true)
			return
		}
        guard let cert=_selectedCert(), let reviewID=reviewGate.begin(identity:cert.reviewSelectionKey) else { return }
		let generator = UIImpactFeedbackGenerator(style: .light)
		generator.impactOccurred()
		issue = nil
		_isSigning = true
		
		FR.signPackageFile(
			app,
			using: _temporaryOptions,
			icon: appIcon,
			certificate: cert, jobID:attempt.jobID, publicationID:attempt.publicationID,
            inputGeneration:routeID.flatMap { SigningRoutes.shared.record($0)?.storedInput },
            sealed:{ generation in
                if let routeID { SigningRoutes.shared.preparedOutput(routeID,attempt:attempt,generation:generation) }
            },
            review:{ report, cancelled in await reviewGate.ask(report,for:reviewID,cancelled:cancelled) }
		) { result in
			if let routeID { SigningRoutes.shared.returned(routeID,attempt:attempt,result:result) }
			switch result {
			case .failure(let error):
				_isSigning = false
                let problem=JobIssue.safe(error)
                let retryCancelled=problem.reason == .userCancelled
                issue = retryCancelled && reviewGate.recovering(reviewID) ? nil : problem
                reviewGate.ended(reviewID,cancelled:retryCancelled)
			case .success(let signedUUID):
                reviewGate.ended(reviewID,cancelled:false)
				if
					routeID == nil, _temporaryOptions.post_deleteAppAfterSigned,
					!app.isSigned
				{
					Storage.shared.deleteApp(for: app)
				}
				
				if routeID == nil && _temporaryOptions.post_installAppAfterSigned {
					onInstallAfterSigning(signedUUID)
				}
				dismiss()
			}
		}
	}
}
