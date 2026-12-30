import Foundation

extension LibraryPayload {
	/// For a newly committed, app-owned version. Caller owns the write-ahead
	/// marker, rollback before database publication, and any compatibility retry.
	static func publishSnapshotProjection(id: UUID, appName: String, generation: String,
		cancelled: @escaping @Sendable () -> Bool) async throws -> URL {
		try await SnapshotProjection.publish(store: BundleSnapshots.shared.root, id: id, appName: appName,
			generation: generation, target: projection(id), markerName: ImportInspection.markerName,
			cancelled: cancelled)
	}
}
