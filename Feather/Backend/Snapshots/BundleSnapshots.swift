import Foundation

enum BundleSnapshotEncodingPolicy: Int, CaseIterable, Sendable {
    case speed = 0, balanced = 1, compact = 2
    static let defaultsKey = "FeatherSnapshotEncodingPolicy-v1"
    /// Same bounded encoding choice for capture from a private directory or a pinned archive.
    static var effectiveValue: Int {
        #if os(iOS) || os(macOS)
        let process = ProcessInfo.processInfo
        if process.isLowPowerModeEnabled || process.thermalState == .serious || process.thermalState == .critical { return speed.rawValue }
        #endif
        return current.rawValue
    }
    static var current: Self {
        guard let value = UserDefaults.standard.object(forKey: defaultsKey) as? NSNumber,
              let policy = Self(rawValue: value.intValue) else { return .balanced }
        return policy
    }
}

/// A *verified* stored version differs from the route checkpoint; this is not object corruption.
struct SnapshotGenerationChanged: Error {}
/// Fixed native check codes only; never include paths, file names or payloads.
struct SnapshotRestoreIntegrity: CustomNSError {
    static let errorDomain = "Feather.SnapshotRestore"
    let errorCode: Int
    var errorUserInfo: [String: Any] { [:] }
}

struct BundleStorageSummary: Sendable {
    let logicalBytes: UInt64
    /// Historical payload newly inserted when this version committed (not physical exclusive size).
    let newPayloadBytes: UInt64?
    let newStoredBytes: UInt64?
}

struct BundleSnapshotStats: Sendable {
    let logicalBytes: UInt64
    /// New uncompressed object payload, excluding filesystem rounding and metadata.
    let newPayloadBytes: UInt64
    /// Actual representation lengths added in this commit, not allocated blocks.
    let newStoredBytes: UInt64
    let entries: UInt64
    let manifestBytes: UInt64
    let manifestSHA256: String
    let appName: String
}

/// Authoritative private data, never a purgeable cache. Success after commit
/// wins over late cancellation. The caller owns its input and staging cleanup.
struct BundleSnapshots: Sendable {
    static let shared = BundleSnapshots()
    let root: URL
    init(root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FeatherBundleSnapshots-v1", isDirectory: true)) {
        self.root = root
    }
    typealias Cancel = @Sendable () -> Bool
    typealias Progress = @Sendable (Int64, Int64) -> Void
    /// Fast routing lookup only. Does not verify data or acquire a read lease.
    func hasVersion(_ id: UUID) -> Bool {
        var s = FSSnapshotStats()
        return fs_snapshot(Int32(FS_EXISTS), root.path, id.uuidString.lowercased(), nil, nil, nil, nil, &s) == 0
    }
    /// Strict lookup for ownership/recovery. The boolean display hint above must not authorize deletion.
    func versionExistsForWrite(_ id: UUID) throws -> Bool {
        var stats = FSSnapshotStats()
        let rc = fs_snapshot(Int32(FS_EXISTS), root.path, id.uuidString.lowercased(), nil, nil, nil, nil, &stats)
        if rc == 0 { return true }
        if rc == ENOENT { return false }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc))
    }

    @discardableResult
    func capture(app: URL, version: UUID, cancelled: @escaping Cancel = { false },
                 progress: @escaping Progress = { _, _ in }) async throws -> BundleSnapshotStats {
        try await run(Int32(FS_CAPTURE), version, app, cancelled, progress)
    }
    func materialize(version: UUID, into directory: URL, expectedManifest: String? = nil, cancelled: @escaping Cancel = { false },
                     progress: @escaping Progress = { _, _ in }) async throws -> URL {
        let result = try await run(Int32(FS_RESTORE), version, directory, cancelled, progress,
                                   expectedManifest: expectedManifest)
        return directory.appendingPathComponent(result.appName, isDirectory: true)
    }
    func validate(version: UUID, cancelled: @escaping Cancel = { false },
                  progress: @escaping Progress = { _, _ in }) async throws -> String {
        try await run(Int32(FS_VALIDATE), version, nil, cancelled, progress).manifestSHA256
    }
    func removeVersion(_ id: UUID) async throws {
        _ = try await run(Int32(FS_DELETE), id, nil, { false }, { _, _ in })
    }
    /// Explicit maintenance only: validates live manifest/reference relationships and
    /// the content of every candidate. Not a cheap number to compute on view load.
    func garbagePreview(cancelled: @escaping Cancel = { false }) async throws -> (count: UInt64, allocatedBytes: UInt64) {
        try await checkedGarbage(apply: false, cancelled: cancelled)
    }
    func collectGarbage() async throws {
        _ = try await checkedGarbage(apply: true, cancelled: { false })
    }
    private func checkedGarbage(apply: Bool, cancelled: @escaping Cancel) async throws -> (count: UInt64, allocatedBytes: UInt64) {
        try Task.checkCancellation()
        let store = root
        let probe = Probe(cancelled, { _, _ in })
        let job = Task.detached(priority: .utility) {
            var n: UInt64 = 0, bytes: UInt64 = 0
            let check: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { p in
                guard let p else { return 1 }
                return Unmanaged<Probe>.fromOpaque(p).takeUnretainedValue().stopped ? 1 : 0
            }
            let rc = withExtendedLifetime(probe) {
                let ctx = Unmanaged.passUnretained(probe).toOpaque()
                return apply ? fs_snapshot_gc_collect(store.path, check, ctx, &n, &bytes)
                             : fs_snapshot_gc_preview(store.path, check, ctx, &n, &bytes)
            }
            if rc == ECANCELED { throw CancellationError() }
            guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
            return (n, bytes)
        }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { probe.stop() })
    }
    /// Explicit maintenance, nonblocking when another operation owns the store.
    /// Retires an expired slot; bytes describe logical coverage, not allocation.
    func memberCheckpoint() async throws -> (token: String, pinnedBytes: UInt64)? {
        try Task.checkCancellation()
        let path = root.path
        return try await Task.detached(priority: .utility) { () throws -> (String, UInt64)? in
            var token = [CChar](repeating: 0, count: 65)
            var covered: UInt64 = 0
            let rc = fs_snapshot_checkpoint_info(path, &token, &covered)
            guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
            guard covered != 0 else { return nil }
            let value = token.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            return (value, covered)
        }.value
    }
    /// The confirmation is bound to the generation inspected by the user.
    func discardMemberCheckpoint(expected: String) async throws {
        try Task.checkCancellation()
        let path = root.path
        try await Task.detached(priority: .utility) {
            let rc = fs_snapshot_checkpoint_discard(path, expected)
            guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
        }.value
    }
    private final class SummaryCollector: @unchecked Sendable {
        // Only the synchronous visitor on the detached operation's one thread touches rows.
        var rows: [UUID: BundleStorageSummary] = [:]
    }
    func storageVersions() async throws -> [UUID: BundleStorageSummary] {
        try Task.checkCancellation()
        let store = root
        let job = Task.detached(priority: .utility) {
            let rows = SummaryCollector()
            let rc = withExtendedLifetime(rows) {
                fs_snapshot_versions(store.path, { ctx, id, logical, added, known, stored in
                    guard let ctx, let id, let key = UUID(uuidString: String(cString: id)) else { return EINVAL }
                    Unmanaged<SummaryCollector>.fromOpaque(ctx).takeUnretainedValue().rows[key] =
                        BundleStorageSummary(logicalBytes: logical, newPayloadBytes: known != 0 ? added : nil, newStoredBytes: known != 0 ? stored : nil)
                    return 0
                }, { _ in Task.isCancelled ? 1 : 0 }, Unmanaged.passUnretained(rows).toOpaque())
            }
            if rc == ECANCELED { throw CancellationError() }
            guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
            return rows.rows
        }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }
    private final class Probe: @unchecked Sendable {
        let cancel: Cancel
        let progress: Progress
        private let lock = NSLock()
        private var flag = false
        init(_ check: @escaping Cancel, _ callback: @escaping Progress) { cancel = check; progress = callback }
        func stop() { lock.lock(); flag = true; lock.unlock() }
        var stopped: Bool { lock.lock(); let local = flag; lock.unlock(); return local || cancel() }
    }
    private func run(_ op: Int32, _ version: UUID?, _ path: URL?, _ cancel: @escaping Cancel,
                     _ progress: @escaping Progress, expectedManifest: String? = nil) async throws -> BundleSnapshotStats {
        try Task.checkCancellation()
        let probe = Probe(cancel, progress)
        let store = root
        let task = Task.detached(priority: .utility) {
            if op == FS_CAPTURE {
                try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            var value = FSSnapshotStats()
            let check: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = { pointer in
                guard let pointer else { return 1 }
                return Unmanaged<Probe>.fromOpaque(pointer).takeUnretainedValue().stopped ? 1 : 0
            }
            let notify: @convention(c) (UnsafeMutableRawPointer?, Int64, Int64) -> Void = { pointer, done, total in
                guard let pointer else { return }
                Unmanaged<Probe>.fromOpaque(pointer).takeUnretainedValue().progress(done, total)
            }
            var restoreCheck: Int32 = 0
            let rc = withExtendedLifetime(probe) {
                let ctx = Unmanaged.passUnretained(probe).toOpaque()
                if op == FS_CAPTURE {
                    let encode = Int32(BundleSnapshotEncodingPolicy.effectiveValue)
                    return fs_snapshot_capture_policy(store.path, version?.uuidString.lowercased(), path?.path,
                                                      encode, check, notify, ctx, &value)
                }
                if op == FS_RESTORE {
                    return fs_snapshot_restore_checked(store.path, version?.uuidString.lowercased(), path?.path,
                                                          expectedManifest, check, notify, ctx, &value, &restoreCheck)
                }
                return fs_snapshot(op, store.path, version?.uuidString.lowercased(), path?.path,
                                   check, notify, ctx, &value)
            }
            if rc == ESTALE && restoreCheck == FS_CHECK_GENERATION { throw SnapshotGenerationChanged() }
            if op == FS_RESTORE && rc == EBADMSG { throw SnapshotRestoreIntegrity(errorCode:Int(restoreCheck)) }
            if rc == ECANCELED { throw CancellationError() }
            guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
            let sha = withUnsafeBytes(of: &value.manifest_sha256) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            let name = withUnsafeBytes(of: &value.app_name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            return BundleSnapshotStats(logicalBytes: value.logical_bytes, newPayloadBytes: value.new_payload_bytes, newStoredBytes: value.new_stored_bytes,
                                       entries: value.entries, manifestBytes: value.manifest_bytes, manifestSHA256: sha, appName: name)
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { probe.stop() })
    }
}
