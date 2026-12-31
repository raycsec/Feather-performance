import Foundation

struct DirectArchiveCapture: Sendable {
	let appName: String
	let manifestSHA256: String
	let inflatedBytes: UInt64
	let resumedBytes: UInt64
	let resumedMembers: UInt64
}
private final class DirectProgress: @unchecked Sendable {
	private let lock = NSLock()
	private var stopped = false
	private let callback: @Sendable (Int64,Int64) -> Void
	private let external: @Sendable () -> Bool
	private var previous: (UInt64,UInt64)?
	private var next: TimeInterval = -.infinity
	init(_ callback:@escaping @Sendable(Int64,Int64)->Void,_ external:@escaping @Sendable()->Bool) {
		self.callback=callback;self.external=external
	}
	func cancel(){ lock.lock();stopped=true;lock.unlock() }
	func tick(_ done:UInt64,_ total:UInt64)->Int32 {
		lock.lock();let cancelled=stopped;lock.unlock()
		if cancelled || external(){return 1}
		let now=ProcessInfo.processInfo.systemUptime
		if previous?.1 != total || (previous?.0 != done && (now>=next || done==total)){
			previous=(done,total);next=now+0.12
			callback(Int64(clamping:done),Int64(clamping:total))
		}
		return 0
	}
}
extension ArchivePinnedSource {
	func captureDirect(store:URL,version:UUID,encoding:Int,
					   progress:@escaping @Sendable(Int64,Int64)->Void,
					   isCancelled:@escaping @Sendable()->Bool) async throws -> DirectArchiveCapture? {
		guard (0...2).contains(encoding) else{throw ArchiveIdentityError.unavailable}
		let control=DirectProgress(progress,isCancelled)
		return try await withTaskCancellationHandler {
			try await Task.detached(priority:.utility) { [self] in
				// Return committed ownership even if a user cancels immediately
				// afterwards. Caller records it before any later cancellation check.
				try borrow(recheck:false){pin in
					var out=FARDirectCaptureResult(), issue=FARPlanIssue()
					let budget=FeatherMemoryBudget.current()
					let status=withExtendedLifetime(control){
						FARCaptureOriginalDetailed(pin,store.path,version.uuidString.lowercased(),Int32(encoding),
										   budget.constrained ? 6<<20 : 32<<20,budget.chunkBytes,64<<20,
										   {ctx,d,t in guard let ctx else{return 1}
											   return Unmanaged<DirectProgress>.fromOpaque(ctx).takeUnretainedValue().tick(d,t)
										   },Unmanaged.passUnretained(control).toOpaque(),&out,&issue)
					}
					if status==FAR_STREAM_FALLBACK{return nil}
					if status != FAR_OK && (out.commit_attempted != 0 || out.abort_errno != 0) {
						// A late sync or rollback error cannot prove that no object
						// exists. Preserve only our private recovery marker; never
						// remove a pre-existing UUID on the basis of this error.
						let posix = out.sink_errno != 0 ? out.sink_errno : out.abort_errno
						throw NSError(domain: posix != 0 ? NSPOSIXErrorDomain : "Feather.ArchiveIO",
									  code: posix != 0 ? Int(posix) : Int(status.rawValue),
									  userInfo:["FeatherCommitAttempted":out.commit_attempted != 0,
												"FeatherCleanupUncertain":true,"FeatherAbortErrno":Int(out.abort_errno)])
					}
					if status==FAR_IO && out.sink_errno != 0 {
						throw NSError(domain:NSPOSIXErrorDomain,code:Int(out.sink_errno))
					}
					if status == FAR_INVALID_ARCHIVE, issue.part != FAR_ZIP_PART_NONE {
                        var detail = [String:Any]()
                        switch issue.part {
                        case FAR_ZIP_PART_CENTRAL: detail["FeatherArchivePart"]="centralHeader"
                        case FAR_ZIP_PART_LOCAL: detail["FeatherArchivePart"]="localHeader"
                        case FAR_ZIP_PART_EXTRA: detail["FeatherArchivePart"]="extraField"
                        default: break
                        }
                        if issue.has_offset != 0, let offset=Int64(exactly:issue.offset) { detail["FeatherArchiveOffset"]=offset }
                        if let member=withUnsafeBytes(of:&issue.member,{String(bytes:$0.prefix(while:{$0 != 0}),encoding:.utf8)}), !member.isEmpty {
                            detail["FeatherArchiveMember"]=member
                        }
                        try FeatherArchiveIO.check(status,localDetails:detail)
                    }
                    try FeatherArchiveIO.check(status)
					let name=withUnsafeBytes(of:&out.snapshot.app_name){String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)}
					let digest=withUnsafeBytes(of:&out.snapshot.manifest_sha256){String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)}
					return DirectArchiveCapture(appName:name,manifestSHA256:digest,
						inflatedBytes:out.replay.inflated_bytes,resumedBytes:out.replay.resumed_bytes,
						resumedMembers:out.replay.resumed_members)
				}
			}.value
		} onCancel:{control.cancel()}
	}
}
