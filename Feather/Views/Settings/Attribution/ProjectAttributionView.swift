//
//  Based on AboutView.swift — original view created by samara on 30.04.2025.
//
import SwiftUI
import NimbleExtensions

enum AttributionWords {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, tableName: "Attribution", comment: "")
    }
}

/// Attribution is a reference, not a feed or an invitation to visit/endorse a repository.
struct ProjectAttributionView: View {
    private static let upstream = "https://github.com/claration/Feather"
    private static let license = Bundle.main.url(forResource: "LICENSE", withExtension: nil)
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    var body: some View {
        List {
            Section {
                Text(verbatim: "Feather")
                    .font(.headline)
                Text(verbatim: Self.upstream)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("attribution.upstream")
                LabeledContent(String.localized("Version")) {
                    Text(verbatim: Bundle.main.version)
                }
                NavigationLink {
                    ScrollView {
                        Text(verbatim: Self.license ?? Self.upstream + "/blob/dcd33d8483120d6c59cf20add4993e9920c39226/LICENSE")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .font(.callout)
                            .textSelection(.enabled)
                            .padding()
                            .accessibilityIdentifier("attribution.licenseText")
                    }
                    .navigationTitle("GPL-3.0")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label(AttributionWords.text("Read the license"), systemImage: "doc.text")
                }
                .accessibilityIdentifier("attribution.readLicense")
            }
            Section(AttributionWords.text("Original contributors")) {
                Text(verbatim: "C (@claration)")
                Text(verbatim: "Asami (@Nyasami)")
                Text(verbatim: "Lakhan Lothiyi (@llsc12)")
            }
        }
        .navigationTitle(AttributionWords.text("Project attribution"))
    }
}
