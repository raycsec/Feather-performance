import SwiftUI

@MainActor struct LegacyMigrationView: View {
    @ObservedObject private var jobs=JobCenter.shared
    @State private var rows: [LegacyVersionChoice] = []
    @State private var selected: LegacyVersionChoice?
    @State private var logical: UInt64?
    @State private var allocated: UInt64?
    @State private var complete = false
    @State private var reviewed = false
    @State private var running = false
    @State private var message: LocalizedStringKey?
    @State private var confirming = false
    @State private var op: Task<Void, Never>?
    @State private var transferred: Int64 = 0
    @State private var total: Int64 = 0
    private func size(_ n:UInt64)->String {ByteCountFormatter.string(fromByteCount:Int64(clamping:n),countStyle:.file)}
    var body: some View {
        List {
            Section {
                Text("Only database-backed versions in this app’s Signed or Unsigned folder can be adopted. Existing signatures and file contents are not changed.")
                Text("Old versions have no private ownership receipt for their Files folder. Feather cannot prove these externally editable files are safe to delete. They stay in Files after migration; automatic reclaimable space is zero.")
            }
            if let selected {
                Section("Selected legacy version") {
                    Text(verbatim:selected.title)
                    if reviewed {
                        LabeledContent("Legacy logical size",value:logical.map(size) ?? "—")
                        LabeledContent("Legacy allocated size",value:allocated.map(size) ?? "—")
                        LabeledContent("Safely reclaimable here",value:size(0))
                        Button("Open retained version in Files") {
                            do {
                                let source=try LibraryPayload.legacySource(id:selected.id,legacy:LibraryPayload.legacyRoot(id:selected.id,signed:selected.signed),strict:false)
                                try source.verify()
                                guard let files=source.url.deletingLastPathComponent().toSharedDocumentsURL() else{throw LegacyIssue.unavailable}
                                Task {if !(await UIApplication.shared.open(files)){message="This Files folder could not be opened."}}
                            } catch {message="This Files folder could not be opened."}
                        }.disabled(running || allocated==nil)
                        if complete {Text("This version already has a private snapshot. The original remains in Files.")}
                        else {Button("Migrate and retain original") {confirming=true}.disabled(running || jobs.jobs.contains{$0.status == .running})}
                    }
                }
            }
            if running {
                if total>0 {ProgressView(value:Double(transferred),total:Double(total))}
                else {ProgressView("Checking version…")}
                Button("Cancel") {op?.cancel()}
            }
            if let message {Text(message).foregroundStyle(.secondary)}
            Section("Legacy versions") {
                if rows.isEmpty {Text("No eligible legacy versions found.")}
                ForEach(rows) {row in Button {select(row)} label:{VStack(alignment:.leading){Text(verbatim:row.title);Text(row.signed ? "Signed":"Imported").font(.caption)}}.disabled(running)}
            }
        }
        .navigationTitle("Legacy library migration")
        .task {do {rows=try await LegacyMigration.choices()} catch {message="Legacy storage or the database is unavailable."}}
        .onDisappear {op?.cancel()}
        .confirmationDialog("Migrate this version into the private library?",isPresented:$confirming,titleVisibility:.visible) {
            Button("Migrate and retain original") {if let selected {migrate(selected)}}
            Button("Cancel",role:.cancel){}
        } message:{Text("Only the selected version is added to shared storage. The original Files folder is never removed.")}
    }
    private func select(_ row:LegacyVersionChoice) {
        selected=row;reviewed=false;logical=nil;allocated=nil;complete=false;running=true;message=nil;total=0
        op=Task {defer{running=false}
            do{let v=try await LegacyMigration.preview(row);try Task.checkCancellation()
                logical=v.0;allocated=v.1;complete=v.2;reviewed=true}
            catch {message="Cannot verify this version. Its files have been retained."}
        }
    }
    private func migrate(_ row:LegacyVersionChoice) {
        running=true;message=nil;total=0;transferred=0
        op=Task {defer{running=false}
            let (events,sink)=AsyncStream<(Int64,Int64)>.makeStream(bufferingPolicy:.bufferingNewest(1))
            let reporter=Task {for await (a,b) in events {transferred=max(0,a);total=max(0,b);try? await Task.sleep(nanoseconds:120_000_000)}}
            defer{sink.finish();reporter.cancel()}
            do{try await LegacyMigration.migrate(row){a,b in sink.yield((a,b))}
                complete=true;message="Verified private snapshot ready. Original files retained."}
            catch LegacyIssue.busy {message="A job owns this version or is running. Try again when jobs finish."}
            catch is CancellationError {message="Migration paused. The original remains available; select the version to resume."}
            catch {message="Cannot verify this version. Its files have been retained."}
        }
    }
}
