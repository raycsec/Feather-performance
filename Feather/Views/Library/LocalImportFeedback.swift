import SwiftUI
import NimbleViews

/// Anchored to the Library, not to the already dismissed document picker.
struct LocalImportFeedback: View {
    let batch: LibraryFileImport.Batch
    let cancelReading: () -> Void
    let clear: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if batch.busy {
                    ProgressView().controlSize(.small)
                    Text(verbatim: TaskWords.text(batch.reading ? "Reading" : "Import"))
                        .accessibilityIdentifier("library.localImport.active")
                } else {
                    Image(systemName: batch.issues.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                    Text(verbatim: batch.issues.isEmpty ? .localized("Imported") :
                        NSLocalizedString("document.title", tableName: "ExternalDocuments", comment: ""))
                }
                Spacer()
                if batch.total > 0 {
                    Text(verbatim: "\(batch.imported) / \(batch.total)").monospacedDigit()
                        .accessibilityIdentifier("library.localImport.count")
                }
                if batch.busy && batch.reading {
                    Button(.localized("Cancel"), role: .cancel) { cancelReading() }
                } else if !batch.busy {
                    Button { clear() } label: { Image(systemName: "xmark.circle") }
                        .accessibilityLabel(.localized("Close"))
                        .accessibilityIdentifier("library.localImport.finished")
                }
            }
            if !batch.issues.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(batch.issues) { issue in
                            if let file = issue.file { Text(verbatim: file).font(.footnote.bold()) }
                            Text(verbatim: issue.reason).font(.footnote)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 88).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal).padding(.vertical, 6).background(.regularMaterial)
         .accessibilityElement(children: .contain)
    }
}
