// Only deliberate picker and confirmation actions can dispatch work. A dismissed sheet owns no worker.
import SwiftUI
import NimbleExtensions
import NimbleViews

enum LibraryFollowUp {
    case signImported(String, route:UUID)
    case installImported(String)
    case installSigned(String)
}

enum RouteWords {
    static func text(_ key:String)->String { NSLocalizedString(key,tableName:"SigningRoutes",comment:"") }
    static func heading(_ p:RoutePhase)->String {
        switch p {
        case .needsFile: return text("Choose the archive again")
        case .importing: return text("1 · Importing the archive")
        case .chooseIdentity: return text("2 · Choose an identity and confirm")
        case .signing: return text("3 · Signing the library copy")
        case .reviewAndConfirm: return text("Review and confirm again")
        case .signed: return text("Signed copy was saved")
        case .keptExisting: return text("Existing signature kept")
        }
    }
    static func detail(_ n:RouteNote)->String {
        switch n {
        case .unconfirmedSnapshot: return text("A local snapshot was prepared, but no signed Library entry was confirmed. The draft is not installable from this history. Check the Library before reviewing a new attempt.")
        case .reselectFile: return text("Files access ended before a library result was confirmed. Select the intended archive again. No bookmark was saved.")
        case .signedItemMissing: return text("The previously signed library item is no longer available.")
        case .importFailed: return text("Import did not finish. Check the file and available storage, then choose a file to retry.")
        case .libraryItemMissing: return text("The exact imported item is no longer in the Library. No other item was substituted.")
        case .signingInterrupted: return text("Signing stopped before a signed library entry was confirmed. Nothing will be re-signed until you review the identity and confirm again.")
        case .signingFailed: return text("No signed result was confirmed. Check the identity, then review and confirm a new attempt.")
        }
    }
}

struct SignFromFilesView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var routes=SigningRoutes.shared
    @ObservedObject private var jobs=JobCenter.shared
    @State var routeID:UUID?
    let followUp:(LibraryFollowUp)->Void
    @State private var recognition: Task<Void,Never>?
    @State private var recognitionID: UUID?
    @State private var picking=false
    @State private var message:String?
    var body:some View {
        NavigationStack {
            Form {
                if routes.unavailable {
                    Text(verbatim:RouteWords.text("Route history is unavailable. Unlock the device and check storage before continuing."))
                    Button(RouteWords.text("Reload")) { routes.refresh() }
                } else if let r=routes.record(routeID) {
                    Section {
                        Text(verbatim:RouteWords.heading(r.phase)).font(.headline)
                        if let note=r.note { Text(verbatim:RouteWords.detail(note)).font(.footnote) }
                        if r.phase == .needsFile { choose }
                        if [.chooseIdentity,.reviewAndConfirm].contains(r.phase),let input=r.importedID {
                            let candidate=ImportInspection.hasHint(input.uuidString)
                            LibraryEvidenceView(uuid: input.uuidString)
                            if candidate {
                                Button(.localized("Install with existing signature")) {
                                    do {
                                        try routes.existing(r.id,imported:input)
                                        finish(.installImported(input.uuidString))
                                    } catch { failed() }
                                }
                            }
                            Button {
                                finish(.signImported(input.uuidString,route:r.id))
                            } label: {
                                if candidate { Text(.localized("Re-sign")) }
                                else { Text(verbatim:RouteWords.text("Review signing options")) }
                            }
                        }
                        if r.phase == .signed, r.note != .signedItemMissing, let signed=r.signedID {
                            // Read-only. Opening a recovered route must not create an InstallSession.
                            LibraryEvidenceView(uuid:signed.uuidString)
                            NavigationLink { SnapshotContentsView(version:signed) } label: {
                                Label(RouteWords.text("Inspect saved signed copy"),systemImage:"folder")
                            }
                            Text(verbatim:RouteWords.text("This is the exact saved Library version, not confirmation of installation. No signing or device action was restarted."))
                                .foregroundStyle(.secondary).font(.footnote)
                        }
                        if let input=r.storedInput, [.chooseIdentity,.reviewAndConfirm].contains(r.phase) {
                            Text(verbatim:RouteWords.text("Saved input generation") + ": " + String(input.manifest.prefix(12)))
                                .font(.footnote.monospaced()).foregroundStyle(.secondary)
                        }
                        if !r.phase.complete {
                            Text(verbatim:RouteWords.text("You can close this screen. Continue the route from Library; signing requires a valid identity and your confirmation."))
                                .foregroundStyle(.secondary).font(.footnote)
                        }
                    }
                    if let child=r.importAttempt { childSection(RouteWords.text("Import attempt"),child) }
                    if let child=r.signAttempt { childSection(RouteWords.text("Signing attempt"),child) }
                    if let prior=r.priorChildren,!prior.isEmpty {
                        Section {
                            DisclosureGroup(RouteWords.text("Previous attempts")) {
                                ForEach(prior.reversed(),id:\.jobID) { child in
                                    let row=jobs.jobs.first(where:{$0.id==child.jobID})
                                    VStack(alignment:.leading) {
                                        Text(verbatim:RouteWords.text(child.kind == .imported ? "Import attempt" : "Signing attempt"))
                                        Text(verbatim:row?.publicState(activeCount:1).heading ?? RouteWords.text("No live child measurement is available."))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    if ![RoutePhase.importing,.signing].contains(r.phase) {
                        Button(RouteWords.text("Remove route from history"),role:.destructive) {
                            do { try routes.forget(r.id);dismiss() } catch { failed() }
                        }
                    }
                } else if routeID == nil {
                    Section {
                        choose
                    } footer: {
                        Text(.localized("Choose an archive from Files or an external drive. Feather reads the original in place; extraction and signing use private staging on this device. The source is never modified."))
                    }
                } else {
                    Text(verbatim:RouteWords.text("Route not found. No other item was selected."))
                }
                if let message { Text(verbatim:message).foregroundStyle(.secondary) }
            }
            .navigationTitle(.localized("Sign from Files"))
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button(.localized("Close")) { dismiss() } } }
            .onAppear { routes.refresh() }
            .onDisappear { recognitionID=nil; recognition?.cancel(); recognition=nil }
            #if targetEnvironment(macCatalyst)
            .fileImporter(isPresented:$picking,allowedContentTypes:ExternalDocumentRouter.selectionTypes) { result in
                if case .success(let file)=result { read(file) }
            }
            #else
            .sheet(isPresented:$picking) {
                FileImporterRepresentableView(allowedContentTypes:ExternalDocumentRouter.selectionTypes,asCopy:false) { urls in
                    picking=false; if let file=urls.first { read(file) }
                }.ignoresSafeArea()
            }
            #endif
        }
    }
    private var choose:some View {
        Button(.localized("Choose IPA, TIPA or ZIP"),systemImage:"folder") { picking=true }
    }
    private func read(_ file:URL) {
        recognition?.cancel()
        let selection=UUID(); recognitionID=selection
        recognition=ExternalDocumentRouter.route([file], accepted: { selected in
            guard recognitionID==selection else {return}; recognitionID=nil
            do { routeID=try routes.importFile(selected,resuming:routeID);message=nil } catch { failed() }
        }, rejected: { reason in
            guard recognitionID==selection else {return}; recognitionID=nil; message=reason
        })
    }
    private func failed() { message=RouteWords.text("The route could not be updated. Check storage and remaining routes, then try again.") }
    private func finish(_ next:LibraryFollowUp) { followUp(next);dismiss() }
    private func childSection(_ title:String,_ a:RouteAttempt)->some View {
        Section(title) {
            if let j=jobs.jobs.first(where:{$0.id==a.jobID}) {
                JobDisplayView(state:j.publicState(activeCount:1)) { state in
                Text(verbatim:state.heading)
                if let issue = j.visibleIssue { JobIssueView(issue: issue) }
                if j.status == .running {
                    JobBar(state:state)
                    if let text=state.percent {Text(verbatim:text).monospacedDigit()}
                    JobTimingView(job:j)
                    if jobs.canCancel(j.id) { Button(TaskWords.text("Cancel"),role:.destructive) { jobs.cancel(j.id) } }
                }
                }
            } else { Text(verbatim:RouteWords.text("No live child measurement is available.")) }
        }
    }
}
