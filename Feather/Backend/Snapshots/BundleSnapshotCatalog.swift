import Foundation

struct BundleSnapshotEntry: Identifiable, Sendable {
    enum Kind: Sendable { case file, directory, symbolicLink }
    let path: String
    let kind: Kind
    let size: UInt64
    let mode: UInt32
    let mtime: Date
    let linkTarget: String?
    var id: String { path }
}
struct BundleSnapshotCursor: Sendable {
    fileprivate let version: UUID
    fileprivate let generation: String
    fileprivate let ordinal: UInt64
}
struct BundleSnapshotPage: Sendable {
    let entries: [BundleSnapshotEntry]
    let next: BundleSnapshotCursor?
}
extension BundleSnapshots {
    private final class PageRows: @unchecked Sendable { var entries: [BundleSnapshotEntry] = [] }
    private final class FileBytes: @unchecked Sendable {
        var data = Data()
        let limit: Int
        init(_ limit: Int) { self.limit = limit }
    }
    private func checked(_ rc: Int32) throws {
        if rc == ECANCELED { throw CancellationError() }
        if rc != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc)) }
    }

    /// Relative to the app root, depth-first in captured order, 1...128 entries.
    /// First access lazily builds a seek index from the sealed manifest (no object reads).
    func page(version: UUID, cursor: BundleSnapshotCursor? = nil, limit: Int = 64) async throws -> BundleSnapshotPage {
        guard (1...128).contains(limit), cursor == nil || cursor?.version == version else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        try Task.checkCancellation()
        let store = root
        let task = Task.detached(priority: .utility) {
            let rows = PageRows()
            var seal = [CChar](repeating: 0, count: 65)
            var next: UInt64 = 0
            var more: Int32 = 0
            let rc = withExtendedLifetime(rows) {
                fs_snapshot_page(store.path, version.uuidString.lowercased(), cursor?.generation, cursor?.ordinal ?? 0,
                                 UInt32(limit), { ctx, path, type, mode, time, size, target in
                    guard let ctx, let path, let name = String(validatingUTF8: path) else { return EILSEQ }
                    let kind: BundleSnapshotEntry.Kind
                    switch type { case 70: kind = .file; case 68: kind = .directory; case 76: kind = .symbolicLink; default: return EINVAL }
                    let link = target.flatMap { String(validatingUTF8: $0) }
                    if target != nil && link == nil { return EILSEQ }
                    Unmanaged<PageRows>.fromOpaque(ctx).takeUnretainedValue().entries.append(
                        BundleSnapshotEntry(path: name, kind: kind, size: size, mode: mode,
                                            mtime: Date(timeIntervalSince1970: Double(time)), linkTarget: link))
                    return 0
                }, { _ in Task.isCancelled ? 1 : 0 }, Unmanaged.passUnretained(rows).toOpaque(), &seal, &next, &more)
            }
            try checked(rc)
            let token = more != 0 ? BundleSnapshotCursor(version: version, generation: String(cString: seal), ordinal: next) : nil
            return BundleSnapshotPage(entries: rows.entries, next: token)
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    /// Verified small regular-file read. Never follows a link and never
    /// returns partial bytes if a digest check fails. Absolute ceiling: 8 MiB.
    func read(version: UUID, path: String, maxBytes: Int) async throws -> Data {
        guard (0...8*1024*1024).contains(maxBytes), !path.utf8.contains(0) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        try Task.checkCancellation()
        let store = root
        let task = Task.detached(priority: .utility) {
            let bytes = FileBytes(maxBytes)
            let rc = withExtendedLifetime(bytes) {
                fs_snapshot_read(store.path, version.uuidString.lowercased(), path, UInt64(maxBytes), { ctx, buffer, n in
                    guard let ctx, let buffer else { return EINVAL }
                    let target = Unmanaged<FileBytes>.fromOpaque(ctx).takeUnretainedValue()
                    guard n <= target.limit - target.data.count else { return EFBIG }
                    target.data.append(buffer.assumingMemoryBound(to: UInt8.self), count: n); return 0
                }, { _ in Task.isCancelled ? 1 : 0 }, Unmanaged.passUnretained(bytes).toOpaque())
            }
            try checked(rc)
            return bytes.data
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }
}
