// This flow only selects an archive. The regular importer owns coordinated,
// security-scoped reads and the job, and never writes to the selected URL.
import SwiftUI
import NimbleExtensions
import NimbleViews

enum LibraryFollowUp {
	case signImported(String)
	case installImported(String)
	case installSigned(String)
}

struct SignFromFilesView: View {
	@Environment(\.dismiss) private var dismiss
	let followUp: (LibraryFollowUp) -> Void
	@State private var picking = false
	@State private var pickerDismissed = true
	@State private var readyToSign: String?
	@State private var waiting = false
	@State private var followWhenReady = true
	@State private var signedCandidate: String?
	@State private var message: String?

	var body: some View {
		NavigationStack {
			Form {
				if let uuid = signedCandidate {
					Section {
						Button(.localized("Install with existing signature")) { finish(.installImported(uuid)) }
						Button(.localized("Re-sign")) { finish(.signImported(uuid)) }
					} header: {
						Text(.localized("Signature detected"))
					} footer: {
						Text(.localized("No signature has been verified yet. Install without changing the app, or explicitly re-sign with your own identity. iOS makes the final verification."))
					}
				} else if waiting {
					Section {
						ProgressView(.localized("Importing from Files"))
						Button(.localized("Continue in Library")) { close() }
					} footer: {
						Text(.localized("The import can finish without opening signing options. Find the imported app in your Library."))
					}
				} else {
					Section {
						Button(.localized("Choose IPA or TIPA"), systemImage: "folder") {
							#if !targetEnvironment(macCatalyst)
							pickerDismissed = false
							#endif
							picking = true
						}
					} footer: {
						Text(.localized("Choose an archive from Files or an external drive. Feather reads the original in place; extraction and signing use private staging on this device. The source is never modified."))
					}
					if let message { Text(verbatim: message).foregroundStyle(.secondary) }
				}
			}
			.navigationTitle(.localized("Sign from Files"))
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(.localized("Close")) { close() }
				}
			}
			.interactiveDismissDisabled(waiting)
			#if targetEnvironment(macCatalyst)
			.fileImporter(isPresented: $picking, allowedContentTypes: [.ipa, .tipa]) { result in
				switch result {
				case .success(let file): read(file)
				case .failure(let error):
					if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription }
				}
			}
			#else
			.sheet(isPresented: $picking, onDismiss: {
				pickerDismissed = true
				openSigningIfReady()
			}) {
				FileImporterRepresentableView(allowedContentTypes: [.ipa, .tipa], asCopy: false) { urls in
					picking = false
					if let file = urls.first { read(file) }
				}
				.ignoresSafeArea()
			}
			#endif
		}
	}

	private func read(_ file: URL) {
		guard !waiting else { return }
		waiting = true; message = nil
		FR.importForSigning(file) { result in
			Task { @MainActor in
				switch result {
				case .success(let uuid):
					let hint = await Task.detached(priority: .utility) { ImportInspection.hasHint(uuid) }.value
					guard followWhenReady else { return }
					waiting = false
					if hint { signedCandidate = uuid } else {
						readyToSign = uuid; openSigningIfReady()
					}
				case .failure(let error):
					guard followWhenReady else { return }
					waiting = false; message = error.localizedDescription
				}
			}
		}
	}

	private func openSigningIfReady() {
		guard pickerDismissed, followWhenReady, let uuid = readyToSign else { return }
		readyToSign = nil; finish(.signImported(uuid))
	}

	private func close() {
		followWhenReady = false
		dismiss()
	}

	private func finish(_ route: LibraryFollowUp) {
		followUp(route)
		close()
	}
}
