// Read-only catalogue. The current page does not map or restore application contents.
import SwiftUI

struct SnapshotContentsView: View {
    let version: UUID
    @State private var rows: [BundleSnapshotEntry] = []
    @State private var cursor: BundleSnapshotCursor?
    @State private var next: BundleSnapshotCursor?
    @State private var previous: [BundleSnapshotCursor?] = []
    @State private var working = false
    @State private var failure: String?
    @State private var pageNumber = 1
    var body: some View {
        List {
            Section {
                HStack {
                    Button("Previous") {
                        guard !previous.isEmpty else { return }
                        cursor = previous.removeLast(); pageNumber -= 1
                    }.disabled(previous.isEmpty || working).buttonStyle(.borderless).accessibilityIdentifier("snapshot.previous")
                    Spacer(); Text(verbatim:"\(pageNumber)").monospacedDigit().accessibilityLabel("Page").accessibilityValue(Text(verbatim:"\(pageNumber)")).accessibilityIdentifier("snapshot.page")
                    Spacer()
                    Button("Next") { guard let next else { return }; previous.append(cursor); cursor=next; pageNumber += 1 }
                        .disabled(next == nil || working).buttonStyle(.borderless).accessibilityIdentifier("snapshot.next")
                }
                if working { ProgressView() }
                if let failure { Text(verbatim:failure).foregroundStyle(.secondary) }
            } footer: { Text("Reads one page of filenames and sizes. Payload bytes are opened only on request.") }
            ForEach(rows) { row in
                NavigationLink { SnapshotItemView(version:version,entry:row) } label: {
                    Label { VStack(alignment:.leading) {
                        Text(verbatim:row.path).lineLimit(2)
                        Text(verbatim:ByteCountFormatter.string(fromByteCount:Int64(clamping:row.size),countStyle:.file))
                            .font(.caption).foregroundStyle(.secondary)
                    } } icon: { Image(systemName:row.symbol) }
                }.accessibilityIdentifier("snapshot.entry")
            }
        }
        .navigationTitle("Package Contents")
        .task(id:pageNumber) {
            working=true;failure=nil; rows=[];next=nil
            do {
                let batch=try await BundleSnapshots.shared.page(version:version,cursor:cursor,limit:64)
                try Task.checkCancellation();rows=batch.entries;next=batch.next
            } catch { if !Task.isCancelled { failure=JobIssue.safe(error).reason.summary } }
            if !Task.isCancelled { working=false }
        }
    }
}
private extension BundleSnapshotEntry {
    var symbol: String { switch kind { case .file:"doc";case .directory:"folder";case .symbolicLink:"link" } }
}
private struct SnapshotItemView: View {
    let version: UUID
    let entry: BundleSnapshotEntry
    @State private var preview: String?
    @State private var working=false
    var body: some View {
        List {
            Section {
                Label { Text(verbatim:entry.path).textSelection(.enabled) } icon: { Image(systemName:entry.symbol) }
                LabeledContent("Bytes",value:entry.size.formatted())
                LabeledContent("Mode",value:String(entry.mode,radix:8))
                LabeledContent("Modified",value:entry.mtime.formatted())
                if let target=entry.linkTarget { LabeledContent("Link target",value:target) }
            }
            if case .file=entry.kind, entry.size <= 512*1024 {
                Section {
                    Button("Verify and inspect small file") { Task { await inspect() } }.disabled(working)
                    if working { ProgressView() }
                    if let preview { Text(verbatim:preview).font(.footnote.monospaced()).textSelection(.enabled) }
                } footer: { Text("Reads and verifies only this file, never follows links or executes bundle code.") }
            }
        }.navigationTitle("Item Details")
    }
    private func inspect() async {
        working=true; defer { working=false }
        do {
            let data=try await BundleSnapshots.shared.read(version:version,path:entry.path,maxBytes:512*1024)
            if entry.path.lowercased().hasSuffix(".plist"),
               let list=try? PropertyListSerialization.propertyList(from:data,options:[],format:nil) as? [String:Any] {
                preview = list.keys.sorted().prefix(80).joined(separator:"\n")
            } else if ["txt","md","json","strings"].contains(URL(fileURLWithPath:entry.path).pathExtension.lowercased()),
                      let text=String(data:data.prefix(4096),encoding:.utf8) {
                preview=String(text.prefix(1500))
            } else { preview = String(format:NSLocalizedString("%@ bytes verified.",comment:"Verified member preview"), data.count.formatted()) + "\n" + data.prefix(32).map { String(format:"%02x",$0) }.joined(separator:" ") }
        } catch { preview=JobIssue.safe(error).reason.summary }
    }
}
