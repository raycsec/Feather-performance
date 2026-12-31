// Standalone simulator acceptance host; never part of Feather or any signed distribution.
import Foundation
import SwiftUI

// The unrelated global task overlay is deliberately absent. The actual review
// view, consent gate, recovery barrier, report and metadata reader are not stubbed.
extension View { func showingJobProgress() -> some View { self } }

@main struct ReviewFixtureApp: App {
    var body: some Scene { WindowGroup { FixtureStart() } }
}

@MainActor private struct FixtureStart: View {
    @StateObject private var gate=SignatureReviewGate()
    @State private var slot=0
    private let ids = (0...1).map { SigningReviewIdentity(recordURI:URL(fileURLWithPath:"/fixture/row-\($0)"),material:"fixture-\($0)") }
    @State private var starts=0
    @State private var completions=0
    @State private var accepted=0
    @State private var rejected=0
    @State private var lastAcceptedGeneration=0
    @State private var picking=false
    @State private var failure=false
    private var folder:URL { FileManager.default.temporaryDirectory.appendingPathComponent("ReviewInputs",isDirectory:true) }
    var body:some View {
        NavigationStack {
            VStack {
                Button("Review signing permissions") { begin() }.accessibilityIdentifier("fixture.begin")
                Text("selected=\(slot)").accessibilityIdentifier("fixture.selected")
                Text("started=\(starts);ended=\(completions);accepted=\(accepted);rejected=\(rejected);last=\(lastAcceptedGeneration)")
                    .accessibilityIdentifier("fixture.counts")
                if failure { Text("fixture failed").accessibilityIdentifier("fixture.failed") }
            }
        }
        .onAppear { gate.appeared() }
        .onDisappear { gate.left() }
        .sheet(item:$gate.presented,onDismiss:{gate.sheetDismissed()}) { report in
            SignatureReviewSheet(report:report,choose:{gate.choose($0,report:report.id)},
                                 recover:{gate.recover($0,report:report.id)})
                .safeAreaInset(edge:.top) {
                    // The counter comes from the caller, not the eligibility decision.
                    Text("review=\(starts)").accessibilityIdentifier("fixture.generation")
                }
        }
        .sheet(isPresented:$picking) {
            Button("Select fixture B") { slot=1; picking=false }.accessibilityIdentifier("fixture.selectB")
        }
        .onChange(of:gate.delivery) { request in
            guard let request else { return }
            Task { @MainActor in
                guard let next=gate.take(request,selected:ids[slot]) else { return }
                switch next {
                case .checkAgain: begin()
                case .chooseAnotherIdentity: picking=true
                case .restoreCredential: failure=true // this fixture has an available credential, not a lost Keychain item
                }
            }
        }
    }

    private func begin() {
        guard let attempt=gate.begin(identity:ids[slot]) else {return}
        starts += 1
        let n=starts, fm=FileManager.default
        do {
            if !fm.fileExists(atPath:folder.path) {try fm.createDirectory(at:folder,withIntermediateDirectories:false)}
            let key=folder.appendingPathComponent(slot == 0 ? "a.p12":"b.p12")
            guard let profile=Bundle.main.url(forResource:"allow",withExtension:"mobileprovision"),
                  let sample=Bundle.main.url(forResource:"supplied",withExtension:"p12") else {throw FixtureError.missing}
            let inputs=PublicSigningInputs.inspect(profile,key:key,credential:.available("ui-fixture"))
            let report=inputs.summary()
            if n==3 && slot==1 {
                // Model the owner supplying their valid input AFTER the current read.
                // This cannot change/approve the already acquired report. The next
                // user-initiated recheck must freshly open and inspect the real bytes.
                try fm.copyItem(at:sample,to:key)
            }
            Task { @MainActor in
                let ok=await gate.ask(report,for:attempt,cancelled:{false})
                if ok { accepted += 1; lastAcceptedGeneration=n } else { rejected += 1 }
                completions += 1
                gate.ended(attempt,cancelled:!ok)
                if ok && n == 4 {
                    let out:[String:Any]=["starts":starts,"completions":completions,"accepted":accepted,
                         "rejected":rejected,"lastAcceptedGeneration":lastAcceptedGeneration,"selected":slot]
                    do {
                        let docs=try fm.url(for:.documentDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
                        try JSONSerialization.data(withJSONObject:out).write(to:docs.appendingPathComponent("recovery-evidence.json"),options:.atomic)
                    } catch { failure=true }
                }
            }
        } catch { failure=true; gate.ended(attempt,cancelled:false) }
    }
    private enum FixtureError: Error {case missing}
}
