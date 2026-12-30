import SwiftUI
import NimbleExtensions
import UniformTypeIdentifiers

struct ServerView: View {
	@State private var showImport = false

	var body: some View {
		Section {
			Button(.localized("Import localhost TLS identity"), systemImage: "lock.doc") { showImport = true }
		} header: {
			Text(.localized("Local HTTPS identity"))
		} footer: {
			Text(.localized("Use your own TLS identity valid for localhost, already trusted by this device. Its private copy is not visible in Files. Feather never downloads keys or changes device trust. Without this identity, use authorized paired installation."))
		}
		.sheet(isPresented: $showImport) {
			IdentityImportView().showingJobProgress()
		}
	}
}

private struct IdentityImportView: View {
	@Environment(\.dismiss) private var dismiss
	@State private var chain: URL?
	@State private var key: URL?
	@State private var choosingKey = false
	@State private var choosing = false
	@State private var saving = false
	@State private var message: String?

	var body: some View {
		NavigationStack {
			Form {
				Section {
					Button {
						choosingKey = false; choosing = true
					} label: {
						Label("chain.pem", systemImage: chain == nil ? "doc" : "checkmark.circle")
					}
					Button {
						choosingKey = true; choosing = true
					} label: {
						Label("private-key.pem", systemImage: key == nil ? "key" : "checkmark.circle")
					}
				} footer: {
					Text(.localized("Select the certificate chain (leaf first) and matching PEM private key separately. Only choose files you control. The originals are read, never modified."))
				}
				Button(.localized("Save TLS identity")) { save() }
					.disabled(saving || chain == nil || key == nil)
				if saving { ProgressView() }
				if let message { Text(verbatim: message) }
			}
			.disabled(saving)
			.navigationTitle(.localized("Local HTTPS identity"))
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(.localized("Done")) { dismiss() }.disabled(saving)
				}
			}
			.fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
				do {
					let url = try result.get()
					if choosingKey { key = url } else { chain = url }
					message = nil
				} catch {
					if (error as NSError).code != NSUserCancelledError {
						message = .localized("The selected file could not be opened.")
					}
				}
			}
			.interactiveDismissDisabled(saving)
		}
	}

	private func save() {
		guard !saving, let chain, let key else { return }
		saving = true; message = nil
		Task { @MainActor in
			do {
				try await Task.detached(priority: .utility) {
					try OTAIdentityImporter.replace(chain: chain, privateKey: key)
				}.value
				self.chain = nil; self.key = nil
				message = .localized("TLS identity saved privately.")
			} catch {
				message = .localized("Import failed. Check file access, that each PEM is at most 256 KiB, and that the key matches a trusted localhost certificate. Any previous identity is unchanged.")
			}
			saving = false
		}
	}
}
