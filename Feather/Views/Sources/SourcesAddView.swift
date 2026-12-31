//
//  SourcesAddView.swift
//  Feather
//
//  Created by samara on 1.05.2025.
//

import SwiftUI
import Foundation
import NimbleViews
import AltSourceKit
import UIKit.UIImpactFeedbackGenerator

// MARK: - View
struct SourcesAddView: View {
	@Environment(\.dismiss) var dismiss
	@State private var importTask: Task<Void, Never>?
	@State private var issue: String?
	@State private var _isImporting = false
	@State private var _sourceURL = ""
	
	// MARK: Body
	var body: some View {
		NBNavigationView(.localized("Add Source"), displayMode: .inline) {
			Form {
				NBSection(.localized("Source URL")) {
					TextField(.localized("Enter Source URL"), text: $_sourceURL)
						.keyboardType(.URL)
						.textInputAutocapitalization(.never)
				} footer: {
					Text(.localized("The only supported repositories are AltStore repositories."))
					Text(verbatim: "[\(String.localized("Learn more about how to setup a repository..."))](https://faq.altstore.io/developers/make-a-source)")
				}
				
				Section {
					Button(.localized("Import"), systemImage: "square.and.arrow.down") {
						importSources(UIPasteboard.general.string)
					}
					
					Button(.localized("Export"), systemImage: "doc.on.doc") {
						let sources = Storage.shared.getSources().compactMap { $0.sourceURL?.absoluteString }
						guard !sources.isEmpty else {
							UIAlertController.showAlertWithOk(
								title: .localized("Error"),
								message: .localized("No sources to export")
							)
							return
						}
						UIPasteboard.general.string = sources.joined(separator: "\n")
						UIAlertController.showAlertWithOk(
							title: .localized("Success"),
							message: .localized("Sources copied to clipboard")
						) {
							dismiss()
						}
					}
				} footer: {
					Text(.localized("Supports importing from KravaSign/MapleSign and ESign."))
				}
				
				if let issue {
					Section { Label(LocalizedStringKey(issue), systemImage: "exclamationmark.triangle") }
				}
			}
			.toolbar {
				NBToolbarButton(role: .cancel)
				
				if !_isImporting {
					NBToolbarButton(
						.localized("Save"),
						style: .text,
						placement: .confirmationAction,
						isDisabled: _sourceURL.isEmpty
					) {
						FR.handleSource(_sourceURL) {
							dismiss()
						}
					}
				} else {
					ToolbarItem(placement: .confirmationAction) {
						ProgressView()
					}
				}
			}
			.onDisappear { importTask?.cancel(); importTask = nil }
		}
	}

	@MainActor
	private func importSources(_ code: String?) {
		guard !_isImporting else { return }
		let parsed = code.map { ASDeobfuscator(with: $0).decode() } ?? []
		let urls = parsed.compactMap { raw -> URL? in
			guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
				["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
			return url
		}
		guard !urls.isEmpty else { issue = "No valid source URLs were found. Copy the list again."; return }
		issue = nil; _isImporting = true
		importTask = Task {
			defer { _isImporting = false; importTask = nil }
			do {
				let batch = try await SourceBatch.load(urls) { url -> ASRepository in
					let (data, response) = try await URLSession.shared.data(from: url)
					guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
					else { throw URLError(.badServerResponse) }
					return try JSONDecoder().decode(ASRepository.self, from: data)
				}
				try Task.checkCancellation()
				guard !batch.ordered.isEmpty else {
					issue = "No readable source metadata was returned. Check the URLs and network connection."
					return
				}
				try Storage.shared.commitImportedSources(batch.ordered)
				if batch.rejectedCount > 0 || parsed.count != urls.count {
					issue = "Some sources could not be read. Successfully imported sources were kept."
				} else { dismiss() }
			} catch is CancellationError {
				// Dismissal cancels in-flight URLSession tasks; no partial batch is persisted.
			} catch {
				issue = "The sources could not be saved. Check available storage and try again."
			}
		}
	}
}
