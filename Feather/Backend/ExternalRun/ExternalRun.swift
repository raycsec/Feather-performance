// Once-only mode. External bytes are read through a scoped pinned tree.
// No Imported/Signed row or persistent snapshot is created.
import Foundation
import Darwin
import OSLog
import Zsign
import ZsignC

struct ExternalRunMetadata: AppInfoPresentable, Sendable {
    let name: String?
    let version: String?
    let identifier: String?
    let date: Date? = nil
    let icon: String? = nil
    let uuid: String? = nil
    let source: URL? = nil
    let isSigned: Bool = true // candidate, NOT a platform trust assertion
}

/// Private workspace lifetime extends through paired transfer or OTA range expiry.
/// Its name is owned by the existing workspace cleaner. No provider URL is deleted.
final class ExternalRunWorkspace: @unchecked Sendable {
    let url: URL
    private let lease: WorkspaceUseLease
    private let lock = NSLock()
    private var created = false
    init(id:UUID) {
        url=FileManager.default.temporaryDirectory.appendingPathComponent("FeatherInstall_" + id.uuidString,isDirectory:true)
        lease=WorkspaceUseLease(url.lastPathComponent)
    }
    func create() throws {
        lock.lock();defer {lock.unlock()}
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        created=true
    }
    deinit {
        if created {
            let directory=url, protection=lease
            // Cleanup stays off main/UI and keeps cleaner exclusion until done.
            DispatchQueue.global(qos:.utility).async {
                try? FileManager.default.removeItem(at:directory)
                protection.release()
            }
        } else {lease.release()}
    }
}

final class ExternalRunPackage: @unchecked Sendable {
    let id: UUID
    private let lock = NSLock()
    private var storage: ExternalRunWorkspace?
    private var stream: VirtualOTAByteSource?
    let metadata: ExternalRunMetadata
    let bundleVersion: String
    let paired: Bool
    let workspace: URL
    var file: URL { workspace.appendingPathComponent("Package.ipa") }
    var byteSource: VirtualOTAByteSource? {
        lock.lock();defer {lock.unlock()};return stream
    }
    init(_ info: ExternalAppInspection, paired:Bool) {
        let id=UUID();self.id=id;self.paired=paired
        metadata=ExternalRunMetadata(name:info.name,version:info.version,identifier:info.identifier)
        bundleVersion=info.bundleVersion
        let owner=ExternalRunWorkspace(id:id);workspace=owner.url;storage=owner
    }
    func create() throws {
        lock.lock();defer {lock.unlock()}
        guard let storage else {throw CancellationError()}
        try storage.create()
    }
    func prepareVirtual(source: ExternalAppSource,staged:URL?,signal:TransferCancellation,
                        progress:@escaping @Sendable(Int64,Int64)->Void) throws {
        lock.lock();let owner=storage;lock.unlock()
        guard let owner,!paired else {throw OTATransportError.unavailable}
        let bytes=try VirtualOTAByteSource(source:source,staged:staged,workspace:owner,signal:signal,progress:progress)
        lock.lock();defer {lock.unlock()}
        guard storage != nil else {throw CancellationError()}
        stream=bytes
    }
    func clean() {
        lock.lock();defer {lock.unlock()}
        stream?.cancel();stream=nil;storage=nil
    }
    deinit {clean()}
}

enum ExternalRun {
    private static let reserve: UInt64 = 64 << 20
    private final class Probe: @unchecked Sendable {
        let signal: TransferCancellation
        let sample: @Sendable (Int64,Int64)->Void
        init(_ signal:TransferCancellation,_ sample:@escaping @Sendable(Int64,Int64)->Void={_,_ in}) {
            self.signal=signal;self.sample=sample
        }
    }
    private static let stop: fe_app_cancel_cb = { ctx in
        guard let ctx else { return 1 }
        return Unmanaged<Probe>.fromOpaque(ctx).takeUnretainedValue().signal.isCancelled ? 1 : 0
    }
    private static let progress: fe_app_progress_cb = { ctx,done,total in
        guard let ctx else { return }
        Unmanaged<Probe>.fromOpaque(ctx).takeUnretainedValue().sample(done,total)
    }
    private static func check(_ rc:Int32) throws {
        if rc==ECANCELED { throw CancellationError() }
        if rc==ESTALE { throw JobIssue(reason:.sourceChanged) }
        if rc==ENOTSUP || rc==EBADMSG { throw ExternalAppError.unsupported }
        guard rc==0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(rc)) }
    }

    private static func available(at url:URL) throws -> UInt64 {
        let values=try url.resourceValues(forKeys:[.volumeAvailableCapacityKey])
        guard let bytes=values.volumeAvailableCapacity,bytes>=0 else { throw JobIssue(reason:.preflightSpace) }
        return UInt64(bytes)
    }

    private static func stage(source:ExternalAppSource,package:ExternalRunPackage,
                              allowCopyFallback:Bool,signal:TransferCancellation,
                              sample:@escaping @Sendable(Int64,Int64)->Void) throws -> FEAppTreeStageStats {
        try source.validate(signal:signal)
        let probe=Probe(signal,sample)
        let context=Unmanaged.passUnretained(probe).toOpaque()
        var code:UInt64=0, stats=FEAppTreeStageStats()
        try withExtendedLifetime(probe) {
            try check(fe_run_signing_bytes(source.tree,stop,context,&code))
            // APFS clones share unchanged extents, not modified executable pages.
            // Reserve conservative room for code rewrite + resource/ZIP metadata.
            guard code <= (UInt64.max-reserve)/2 else { throw JobIssue(reason:.preflightSpace) }
            let scratch=code*2+reserve
            let free=try available(at:package.workspace)
            guard free>=scratch else { throw JobIssue(reason:.preflightSpace) }
            let budget:UInt64=allowCopyFallback ? min(UInt64(source.logicalBytes),free-scratch) : 0
            var reason = FE_APP_STAGE_NONE
            let rc=fe_app_tree_stage_ex(source.tree,package.workspace.path,source.name,budget,stop,progress,context,&stats,&reason)
            if rc==ENOSPC {
                if reason==FE_APP_STAGE_COPY_BUDGET {
                    // Explicitly withheld copy permission is not a full disk.
                    // A permitted copy can instead exceed the free-minus-reserve budget.
                    throw JobIssue(reason:allowCopyFallback ? .preflightSpace : .cloneCopyPermission)
                }
                if reason==FE_APP_STAGE_SPACE { throw JobIssue(reason:.preflightSpace) }
            }
            try check(rc)
            try signal.check()
            // Re-check after successful per-file clones and any explicitly allowed copies.
            guard try available(at:package.workspace)>=scratch else { throw JobIssue(reason:.preflightSpace) }
        }
        return stats
    }
    /// Shared, read-only structural preflight. It must precede the first output
    /// byte for both OTA representations, and is not an OS trust decision.
    static func requireInstallCandidate(_ tree:OpaquePointer, expected:ExternalAppInspection,
                                        signal:TransferCancellation) throws {
        try signal.check()
        let current=try ExternalAppInspection.inspect(tree,requireCandidate:true,cancelled:{signal.isCancelled})
        guard current.identifier==expected.identifier,current.bundleVersion==expected.bundleVersion,
              !current.bundleVersion.isEmpty else {throw ExternalAppError.bundleMetadata}
        guard current.signatureCandidate else {throw ExternalAppError.directSigningMaterials}
        let p=Probe(signal)
        try withExtendedLifetime(p) {
            try check(fe_run_check_signed_candidate(tree,stop,Unmanaged.passUnretained(p).toOpaque()))
        }
    }
    private static func makeIPA(source:ExternalAppSource,staged:URL?,package:ExternalRunPackage,
                                signal:TransferCancellation,sample:@escaping @Sendable(Int64,Int64)->Void) throws {
        try source.validate(signal:signal)
        let probe=Probe(signal,sample),context=Unmanaged.passUnretained(probe).toOpaque()
        try withExtendedLifetime(probe) {
            if let staged {
                var tree:OpaquePointer?
                try check(fe_app_tree_open(staged.path,&tree,stop,context))
                guard let tree else { throw ExternalAppError.unsupported }
                defer {fe_app_tree_close(tree)}
                try requireInstallCandidate(tree,expected:source.inspection,signal:signal)
                try check(fe_run_package_staged(tree,source.tree,source.name,package.workspace.path,reserve,1,stop,progress,context))
            } else {
                try requireInstallCandidate(source.tree,expected:source.inspection,signal:signal)
                try check(fe_run_package(source.tree,source.name,package.workspace.path,reserve,1,stop,progress,context))
            }
        }
        try source.validate(signal:signal);try signal.check()
    }

    private static func signed(staged:URL,profile:URL,key:URL,password:String,binding:ReviewedSigningMaterial,
                               signal:TransferCancellation,progress:@escaping @Sendable (Bool,Int64,Int64) async->Void) async throws {
        try signal.check()
        typealias Sample = (Bool,Int64,Int64)
        let (samples,sink)=AsyncStream<Sample>.makeStream(bufferingPolicy:.bufferingNewest(2))
        let reporter=Task { for await (finished,done,total) in samples { await progress(finished,done,total) } }
        let trace = ReviewedSignerTrace()
        let status=zsign_reviewed_resources_diagnostic(staged.path,profile.path,key.path,password,binding.leaf,binding.profile,
            {signal.isCancelled},{finished,done,total in _=sink.yield((finished,done,total))},{code,member in trace.record(code,member:member)},{_ in})
        sink.finish();await reporter.value
        try signal.check()
        try trace.check(status:status) { ImportInspection.signedOutputIssue(staged) }
    }

    /// Must be invoked by the explicit native action. Nil identity does not
    /// mean ad-hoc signing; it means preserve existing candidate bytes verbatim.
    @MainActor static func start(source:ExternalAppSource,certificate:CertificatePair?=nil,
                           allowCopyFallback:Bool=false, virtualOTA:Bool=false,
                           review:@escaping @MainActor(SignatureReview,@escaping @Sendable()->Bool) async->Bool,
                           stageResult:@escaping @MainActor(UInt64,UInt64)->Void={_,_ in},
                           completion:@escaping @MainActor(Result<Void,Error>)->Void={_ in}) {
        let jobs=JobCenter.shared,signal=TransferCancellation()
        let id=jobs.start(certificate == nil ? .install : .sign,title:"",stage:"Preparing",
                          presentationPurpose:certificate == nil ? .packagePreparation : nil) {signal.cancel()}
        jobs.noteInput(id,bundleID:source.inspection.identifier)
        let paired=UserDefaults.standard.integer(forKey:"Feather.installationMethod")==1
        let stream=virtualOTA
        let package=ExternalRunPackage(source.inspection,paired:paired)
        // This task is retained by its operation, not by a running sheet.
        Task {
            var lane=false, handedOff=false
            var revalidateIdentity: (@MainActor () async throws -> Void)?
            defer {if lane {jobs.release(id)};if !handedOff {package.clean()}}
            do {
                // Never substitute a full IPA without consent if settings changed.
                guard !stream || !paired else {throw OTATransportError.unavailable}
                guard source.inspection.identifier != Bundle.main.bundleIdentifier else { throw InstallSessionFailure.unsafeSelfInstall }
                let staged:URL?
                try await jobs.acquire(id,resource:.io,inputBytes:source.logicalBytes);lane=true
                try jobs.checkRunning(id)
                try await Task.detached(priority:.utility) {try package.create()}.value
                if let certificate {
                    guard let selectedID=certificate.uuid else { throw SigningFileHandlerError.standardSigningRequired }
                    let selectedProfile=Storage.shared.getFile(.provision,from:certificate),selectedKey=Storage.shared.getFile(.certificate,from:certificate)
                    guard let profile=selectedProfile,let key=selectedKey else {
                        jobs.release(id);lane=false
                        let credential=Storage.shared.reviewCredential(certificate)
                        let inputs=await Task.detached(priority:.utility) {
                            PublicSigningInputs.inspect(selectedProfile,key:selectedKey,credential:credential)
                        }.value
                        let report=inputs.preliminary(savedFlag:certificate.revoked,storedExpired:certificate.expiration.map{$0<=Date()} ?? false)
                        guard await review(report,{signal.isCancelled}) else { throw CancellationError() }
                        throw SigningFileHandlerError.standardSigningRequired
                    }
                    let validateRecord: @MainActor () throws -> Void = {
                        guard certificate.uuid==selectedID,!certificate.isDeleted,
                              certificate.managedObjectContext===Storage.shared.context,!certificate.revoked,
                              certificate.expiration.map({$0>Date()}) ?? true,
                              Storage.shared.getFile(.provision,from:certificate)==profile,
                              Storage.shared.getFile(.certificate,from:certificate)==key else {
                            throw JobIssue(reason:.signingReviewChanged)
                        }
                        try Storage.shared.checkSigningCertificate(certificate, id: selectedID)
                    }
                    try validateRecord()
                    let credential=Storage.shared.reviewCredential(certificate)
                    let inputs=await Task.detached(priority:.utility) { PublicSigningInputs.inspect(profile,key:key,credential:credential) }.value
                    let preliminary=inputs.preliminary(savedFlag:certificate.revoked,storedExpired:certificate.expiration.map{$0<=Date()} ?? false)
                    guard preliminary.permitsConfirmation,let binding=ReviewedSigningMaterial(inputs) else {
                        jobs.release(id);lane=false
                        guard await review(preliminary,{signal.isCancelled}) else { throw CancellationError() }
                        throw SigningFileHandlerError.standardSigningRequired
                    }
                    let stats=try await jobs.measuringBytes(id,stage:.copying) { samples in
                        try await Task.detached(priority:.utility) {
                            try stage(source:source,package:package,allowCopyFallback:allowCopyFallback,signal:signal,sample:{samples.offer($0,$1)})
                        }.value
                    }
                    stageResult(stats.clone_bytes,stats.copied_bytes)
                    Logger(subsystem:"Feather",category:"ExternalRun").info("Writable stage: same-volume=\(stats.same_volume,privacy:.public) cloned logical bytes=\(stats.clone_bytes,privacy:.public) copied bytes=\(stats.copied_bytes,privacy:.public)")
                    let app=package.workspace.appendingPathComponent(source.name,isDirectory:true)
                    staged=app
                    // The path-based signer may inspect Info.plists beyond .app/.appex.
                    // Preserve the exact normal-library fresh-tree admission before review/signing.
                    try await LegacySigningAdmission.check(app,cancelled:{signal.isCancelled})
                    try jobs.checkRunning(id);jobs.progress(id,stage:"Checking signature")
                    let report=try await Task.detached(priority:.utility) {
                        try ReviewTargets.review(app:app,inputs:inputs,cancelled:{signal.isCancelled})
                    }.value
                    jobs.release(id);lane=false
                    jobs.progress(id,stage:"Waiting for confirmation")
                    let accepted=await review(report,{signal.isCancelled})
                    try jobs.checkRunning(id)
                    guard accepted else {throw CancellationError()}
                    guard report.permitsConfirmation else {throw SigningFileHandlerError.standardSigningRequired}
                    try await jobs.acquire(id,resource:.sign,inputBytes:source.logicalBytes);lane=true
                    try jobs.checkRunning(id)
                    try validateRecord()
                    guard let data=try? CertificateSecret.read(selectedID),let currentPassword=String(data:data,encoding:.utf8) else {
                        throw JobIssue(reason:.signingReviewChanged)
                    }
                    try await Task.detached(priority:.utility) {
                        try source.validate(signal:signal)
                        let current=PublicSigningInputs.inspect(profile,key:key,password:currentPassword)
                        guard ReviewedSigningMaterial(current)==binding,current.summary().permitsConfirmation else {
                            throw JobIssue(reason:.signingReviewChanged)
                        }
                    }.value
                    jobs.progress(id,stage:"Signing")
                    try await Task.detached(priority:.utility) {
                        try await signed(staged:app,profile:profile,key:key,password:currentPassword,binding:binding,signal:signal) { finished,read,total in
                            if finished {await jobs.progress(id,stage:TaskPhase.finishingSignature.rawValue)}
                            else {await jobs.progress(id,stage:TaskPhase.readingMainResources.rawValue,current:read,total:total,unit:.bytes)}
                        }
                    }.value
                    revalidateIdentity = {
                        try validateRecord()
                        guard let finalData=try? CertificateSecret.read(selectedID),let finalPassword=String(data:finalData,encoding:.utf8) else {
                            throw JobIssue(reason:.signingReviewChanged)
                        }
                        try await Task.detached(priority:.utility) {
                            let current=PublicSigningInputs.inspect(profile,key:key,password:finalPassword)
                            guard ReviewedSigningMaterial(current)==binding,current.summary().permitsConfirmation else {
                                throw JobIssue(reason:.signingReviewChanged)
                            }
                        }.value
                        try validateRecord()
                    }
                    try await revalidateIdentity?()
                    jobs.release(id);lane=false
                    try await jobs.acquire(id,resource:.io,inputBytes:source.logicalBytes);lane=true
                } else {
                    staged=nil
                    guard source.inspection.signatureCandidate else {throw ExternalAppError.directSigningMaterials}
                }
                try jobs.checkRunning(id)
                try await jobs.measuringBytes(id,stage:.packaging) { samples in
                    try await Task.detached(priority:.utility) {
                        if stream {
                            try package.prepareVirtual(source:source,staged:staged,signal:signal,progress:{samples.offer($0,$1)})
                        } else {
                            try makeIPA(source:source,staged:staged,package:package,signal:signal,sample:{samples.offer($0,$1)})
                            if let staged {try FileManager.default.removeItem(at:staged)}
                        }
                    }.value
                }
                try await revalidateIdentity?()
                try jobs.checkRunning(id);try signal.check()
                jobs.release(id);lane=false
                // The installer separately owns this lease and separately reports device
                // confirmation or system handoff; creating the temporary IPA is not install success.
                _=InstallCoordinator.shared.session(for:package)
                handedOff=true
                jobs.finish(id,detail:ExternalAppWords.t(stream ? "Streaming package ready (installation not confirmed)" : "Temporary IPA ready"))
                completion(.success(()))
            } catch {
                // Keep the Jobs reason (including an earlier cancellation/expiry), but let the
                // picker show the specific, path-free inspection message instead of workerFailed.
                if let folderError=error as? ExternalAppError {
                    let reason: DiagnosticReason = folderError == .directSigningMaterials ? .signatureNotDetected : .workerFailed
                    let issue=jobs.stopWithError(id,JobIssue(reason:reason))
                    if issue.reason == reason { completion(.failure(folderError)) }
                    else { completion(.failure(issue)) }
                } else { completion(.failure(jobs.stopWithError(id,error))) }
            }
        }
    }
}
