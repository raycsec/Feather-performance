// ArchiveView.swift — export and library encoding are independent policies.
import SwiftUI
import Zip
import NimbleViews

struct ArchiveView: View {
    @AppStorage("Feather.compressionLevel") private var compressionLevel = 4
    @AppStorage("Feather.useShareSheetForArchiving") private var useShareSheet = false
    @AppStorage(BundleSnapshotEncodingPolicy.defaultsKey)
    private var libraryPolicy = BundleSnapshotEncodingPolicy.balanced.rawValue

    var body: some View {
        NBList(.localized("Archive & Compression")) {
            Section {
                Picker(.localized("Compression Level"), systemImage: "archivebox", selection: $compressionLevel) {
                    ForEach(ZipCompression.allCases, id: \.rawValue) { level in
                        Text(level.label).tag(level.rawValue)
                    }
                    Text("Adaptive (content-aware)").tag(4)
                }
            } footer: {
                Text("This setting controls exported IPA files, not the library on this device.")
            }
            Section {
                Picker(selection: $libraryPolicy) {
                    Text("Fastest writes").tag(BundleSnapshotEncodingPolicy.speed.rawValue)
                    Text("Balanced storage").tag(BundleSnapshotEncodingPolicy.balanced.rawValue)
                    Text("Prefer smaller storage").tag(BundleSnapshotEncodingPolicy.compact.rawValue)
                } label: {
                    Label("New library data", systemImage: "internaldrive")
                }
                .accessibilityIdentifier("archive.libraryEncoding")
            } footer: {
                Text("Identical data is reused in every mode. Fastest writes stores new data without compression. Balanced compresses obvious repeats; smaller storage also tests other promising data. Changes do not rewrite your library. Power and memory limits take priority.")
            }
            Section {
                Toggle(.localized("Show Sheet when Exporting"), systemImage: "square.and.arrow.up", isOn: $useShareSheet)
            } footer: {
                Text(.localized("Toggling show sheet will present a share sheet after exporting to your files."))
            }
        }
    }
}
