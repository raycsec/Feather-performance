//
//  CertificatesAddView.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import SwiftUI
import NimbleViews
import UniformTypeIdentifiers

// MARK: - View
struct CertificatesAddView: View {
	@Environment(\.dismiss) private var dismiss
	
	@State private var _p12URL: URL? = nil
	@State private var _provisionURL: URL? = nil
	@State private var _p12Password: String = ""
	@State private var _certificateName: String = ""
	
	@State private var _interaction = IdentityImportPresentation()
	@State private var _isImportingP12Presenting = false
	@State private var _isImportingMobileProvisionPresenting = false
	
	var saveButtonDisabled: Bool {
		_interaction.saving || _p12URL == nil || _provisionURL == nil
	}
	
	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("New Certificate"), displayMode: .inline) {
			Form {
				NBSection(.localized("Files")) {
					_importButton(_p12URL == nil ? .localized("Import Certificate File") : ReviewWords.t("Choose another identity"), file: _p12URL) {
						_isImportingP12Presenting = true
					}
					#if targetEnvironment(macCatalyst)
					.fileImporter(
						isPresented: $_isImportingP12Presenting,
						allowedContentTypes: [.p12]
					) { result in
						guard let url = try? result.get() else { return }
						_selectIdentity(url)
					}
					#endif
					_importButton(.localized("Import Provisioning File"), file: _provisionURL) {
						_isImportingMobileProvisionPresenting = true
					}
					#if targetEnvironment(macCatalyst)
					.fileImporter(
						isPresented: $_isImportingMobileProvisionPresenting,
						allowedContentTypes: [.mobileProvision]
					) { result in
						guard let url = try? result.get() else { return }
						_provisionURL = url
					}
					#endif
				}
				NBSection(.localized("Password")) {
					SecureField(.localized("Enter Password"), text: $_p12Password)
				} footer: {
					Text(.localized("Enter the password associated with the private key. Leave it blank if theres no password required."))
				}
				
				Section {
					TextField(.localized("Nickname (Optional)"), text: $_certificateName)
				}
			}
			.disabled(_interaction.saving)
			.interactiveDismissDisabled(_interaction.saving)
			.onAppear { _interaction.appear() }
			.onDisappear { _interaction.disappear(); _p12Password = "" }
			.toolbar {
				// NBToolbarButton is ToolbarContent, not a View. Use the same
				// supported isDisabled: initializer as the Save item below.
				NBToolbarButton(
					.localized("Cancel"),
					systemImage: "xmark",
					style: .icon,
					placement: .cancellationAction,
					isDisabled: !_interaction.canCancel
				) {
					guard _interaction.requestCancel() else { return }
					dismiss()
				}
				
				NBToolbarButton(
					.localized("Save"),
					style: .text,
					placement: .confirmationAction,
					isDisabled: saveButtonDisabled
				) {
					_saveCertificate()
				}
			}
			#if !targetEnvironment(macCatalyst)
			.sheet(isPresented: $_isImportingP12Presenting) {
				FileImporterRepresentableView(
					allowedContentTypes: [.p12],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self._selectIdentity(selectedFileURL)
					}
				)
				.ignoresSafeArea()
			}
			.sheet(isPresented: $_isImportingMobileProvisionPresenting) {
				FileImporterRepresentableView(
					allowedContentTypes: [.mobileProvision],
					onDocumentsPicked: { urls in
						guard let selectedFileURL = urls.first else { return }
						self._provisionURL = selectedFileURL
					}
				)
				.ignoresSafeArea()
			}
			#endif
		}
	}
}

// MARK: - Extension: View
extension CertificatesAddView {
	@ViewBuilder
	private func _importButton(
		_ title: String,
		file: URL?,
		action: @escaping () -> Void
	) -> some View {
		Button(action: action) {
			VStack(alignment: .leading, spacing: 2) {
				Text(verbatim: title)
				if let file {
					Text(verbatim: file.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
				}
			}
		}
		.disabled(_interaction.saving)
	}
}

// MARK: - Extension: View (import)
extension CertificatesAddView {
	private func _selectIdentity(_ url: URL) {
		// Even a reselected URL can now represent a different protected file.
		// Keep the independent profile and nickname; never carry consent or a secret to the replacement.
		guard !_interaction.saving else { return }
		_p12Password = ""
		_p12URL = url
	}

	private func _saveCertificate() {
		guard let p12URL = _p12URL, let provisionURL = _provisionURL, let ticket = _interaction.begin() else { return }

		FR.handleCertificateFiles(
			p12URL: p12URL,
			provisionURL: provisionURL,
			p12Password: _p12Password,
			certificateName: _certificateName
		) { error in
			guard _interaction.finish(ticket) else { return }
			if let error {
                let details=(error as? SigningIdentityProblem).map { $0.displayText(using:ReviewWords.t) }
                UIAlertController.showAlertWithOk(title: .localized("Certificate"),
                    message: details ?? ReviewWords.t("A required signing check is incomplete."))
				return
			}
			_p12Password = ""; dismiss()
		}
	}
}

