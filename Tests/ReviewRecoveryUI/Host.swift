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
    @State private var repairing=false
    @State private var reviewAfterRepair=false
    @State private var saved:Data?
    @State private var commits=0
    @State private var rejectedEntry=0
    private var repairMode:Bool { ProcessInfo.processInfo.arguments.contains("--missing-credential-fixture") }

    private var folder:URL { FileManager.default.temporaryDirectory.appendingPathComponent(repairMode ? "MissingCredentialFixture":"ReviewInputs",isDirectory:true) }
    // This is the isolated synthetic host, not Feather. Keep only fixed phase,
    // case, and generation. No certificate/credential, identity name or path.
    private enum Stage:String {
        case entered="host-visible", begin="begin-accepted", read="report-read", presented="sheet-visible"
        case form="repair-form-visible", rejected="repair-rejected", added="credential-added"
        case selected="identity-selected", ended="worker-ended", receipt="consent-receipt-written", error="fixture-error"
    }
    private func note(_ phase:Stage) {
        guard let docs = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first else { return }
        let row:[String:Any]=["phase":phase.rawValue,"generation":starts,"case":repairMode ? "credential":"reselection"]
        if let data=try? JSONSerialization.data(withJSONObject:row) {
            try? data.write(to:docs.appendingPathComponent("review-stage.json"),options:.atomic)
        }
    }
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
        .onAppear { note(.entered); gate.appeared() }
        .onDisappear { gate.left() }
        .sheet(item:$gate.presented,onDismiss:{gate.sheetDismissed()}) { report in
            SignatureReviewSheet(report:report,choose:{gate.choose($0,report:report.id)},
                                 recover:{gate.recover($0,report:report.id)})
                .onAppear { note(.presented) }
                .safeAreaInset(edge:.top) {
                    // The counter comes from the caller, not the eligibility decision.
                    Text("review=\(starts)").accessibilityIdentifier("fixture.generation")
                }
        }
        .sheet(isPresented:$repairing,onDismiss:{
            if reviewAfterRepair {
                reviewAfterRepair=false
                Task { @MainActor in begin() }
            }
        }) {
            NavigationStack {
                SigningCredentialRepairForm(save:{ supplied,explicitEmpty in
                    guard let profile=Bundle.main.url(forResource:"allow",withExtension:"mobileprovision"),
                          let key=Bundle.main.url(forResource:"supplied",withExtension:"p12") else { throw FixtureError.missing }
                    do {
                        let recovery=try CredentialRecovery.prepare(profile:profile,key:key,password:supplied,confirmEmpty:explicitEmpty)
                        try recovery.commit(profile:profile,key:key,requireLiveMissing:{
                            guard saved==nil else { throw SigningIdentityProblem.alreadyPresent }
                        },addIfAbsent:{ bytes in
                            guard saved==nil else { throw SigningIdentityProblem.alreadyPresent }
                            saved=bytes; commits += 1; note(.added) // Test-only process memory; never write a plaintext credential to disk.
                        })
                    } catch {
                        if let problem=error as? SigningIdentityProblem,problem == .passwordOrIntegrity {rejectedEntry += 1; note(.rejected)}
                        throw error
                    }
                },didSave:{
                    reviewAfterRepair=true; repairing=false
                }).onAppear { note(.form) }
            }
        }
        .sheet(isPresented:$picking) {
            Button("Select fixture B") { slot=1; note(.selected); picking=false }.accessibilityIdentifier("fixture.selectB")
        }
        .onChange(of:gate.delivery) { request in
            guard let request else { return }
            Task { @MainActor in
                guard let next=gate.take(request,selected:ids[slot]) else { return }
                switch next {
                case .checkAgain: begin()
                case .chooseAnotherIdentity: picking=true
                case .restoreCredential: if repairMode { repairing=true } else { failure=true }
                }
            }
        }
    }

    private func begin() {
        guard let attempt=gate.begin(identity:ids[slot]) else {return}
        starts += 1; note(.begin)
        let n=starts, fm=FileManager.default
        do {
            if !fm.fileExists(atPath:folder.path) {try fm.createDirectory(at:folder,withIntermediateDirectories:false)}
            let key=folder.appendingPathComponent(slot == 0 ? "a.p12":"b.p12")
            guard let profile=Bundle.main.url(forResource:"allow",withExtension:"mobileprovision"),
                  let sample=Bundle.main.url(forResource:"supplied",withExtension:"p12") else {throw FixtureError.missing}
            let credential:ReviewCredential
            if repairMode {
                credential=saved.flatMap { String(data:$0,encoding:.utf8) }.map(ReviewCredential.available) ?? .unavailable(.secretMissing)
            } else { credential = .available("ui-fixture") }
            let inputs=PublicSigningInputs.inspect(profile,key:repairMode ? sample:key,credential:credential)
            let report=inputs.summary(); note(.read)
            if n==3 && slot==1 {
                // Model the owner supplying their valid input AFTER the current read.
                // This cannot change/approve the already acquired report. The next
                // user-initiated recheck must freshly open and inspect the real bytes.
                try fm.copyItem(at:sample,to:key)
            }
            Task { @MainActor in
                let ok=await gate.ask(report,for:attempt,cancelled:{false})
                if ok { accepted += 1; lastAcceptedGeneration=n } else { rejected += 1 }
                completions += 1; note(.ended)
                gate.ended(attempt,cancelled:!ok)
                if ok && n == (repairMode ? 2:4) {
                    var out:[String:Any]=["starts":starts,"completions":completions,"accepted":accepted,
                         "rejected":rejected,"lastAcceptedGeneration":lastAcceptedGeneration,"selected":slot]
                    if repairMode {out["writes"]=commits;out["rejectedWrongCredential"]=rejectedEntry}
                    do {
                        let docs=try fm.url(for:.documentDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
                        try JSONSerialization.data(withJSONObject:out).write(to:docs.appendingPathComponent(repairMode ? "credential-evidence.json":"recovery-evidence.json"),options:.atomic)
                        note(.receipt)
                    } catch { failure=true; note(.error) }
                }
            }
        } catch { failure=true; note(.error); gate.ended(attempt,cancelled:false) }
    }
    private enum FixtureError: Error {case missing}
}
