//
//  IPAHandler.swift
//  Feather
//
//  Created by samara on 11.04.2025.
//

import Foundation
import SwiftUI

final class AppFileHandler: NSObject, @unchecked Sendable {
	private let _fileManager = FileManager.default
	private let _uuid: String
	var libraryID: String { _uuid }
	private var _workspaceLease: WorkspaceUseLease?
	private let _uniqueWorkDir: URL
	var uniqueWorkDirPayload: URL?

	private let _ipa: URL
	private let _install: Bool
	private let _download: Download?
	private let _sourceProvenance: SourceAppProvenance?
	
	init(
		file ipa: URL,
		install: Bool = false,
		download: Download? = nil,
		sourceProvenance: SourceAppProvenance? = nil
	) {
		// A durable inbox attempt records its actual publication UUID before processing.
		// Scratch staging always has a fresh UUID, independent of that library identity.
		self._uuid = (download?.inboxVersionID ?? UUID()).uuidString
		self._ipa = ipa
		self._install = install
		self._download = download
		self._sourceProvenance = sourceProvenance ?? download?.sourceProvenance
		self._uniqueWorkDir = _fileManager.temporaryDirectory
			.appendingPathComponent("FeatherImport_\(UUID().uuidString)", isDirectory: true)
		
		super.init()
		_workspaceLease = WorkspaceUseLease(_uniqueWorkDir.lastPathComponent)
	}
	
	/// Kept for the existing import sequence. The archive itself is never
	/// copied into staging: coordinated scoped access lives through extraction.
	func copy() async throws {
		try _fileManager.createDirectoryIfNeeded(at: _uniqueWorkDir)
	}

    private var captured = false
    private var saved = false
    private var stagedApp: URL?
    private(set) var manifestSHA256: String?
    private(set) var directEvidence: DirectArchiveCapture?
    var preparedForPublication: Bool { captured && stagedApp != nil && manifestSHA256 != nil }

    /// nil/false is for a known compatibility boundary only. CRC, source change,
    /// cancellation, missing required metadata or disk errors never get a success fallback.
    func captureDirect(_ source: ArchivePinnedSource, cancelled: @escaping @Sendable () -> Bool,
                       progress: @escaping @Sendable (Int64, Int64) -> Void,
                       examiningProjection: @escaping @Sendable () async -> Void) async throws -> Bool {
        guard let id = UUID(uuidString: _uuid) else { throw ImportInspection.Failure.invalidPayload }
        try LibraryPayload.reserveCapture(id)
        var owned = false
        do {
            guard let info = try await source.captureDirect(store: BundleSnapshots.shared.root, version: id,
                                                             encoding: BundleSnapshotEncodingPolicy.effectiveValue,
                                                             progress: progress, isCancelled: cancelled) else {
                // An ineligible plan has not started a store transaction. Keep the original source.
                LibraryPayload.published(id)
                return false
            }
            owned = true
            if cancelled() { throw CancellationError() }
            await examiningProjection()
            let view = try await LibraryPayload.publishSnapshotProjection(id: id, appName: info.appName,
                                                                         generation: info.manifestSHA256, cancelled: cancelled)
            stagedApp = view
            directEvidence = info
            manifestSHA256 = info.manifestSHA256
            captured = true
            return true
        } catch SnapshotProjectionError.requiresInspection {
            // The bounded preview cannot safely classify this valid-but-unusual executable.
            // Roll back our unpublished version before reusing the same pinned source normally.
            try await LibraryPayload.abort(id)
            return false
        } catch {
            if owned { try? await LibraryPayload.abort(id) }
            else { LibraryPayload.preserveUnownedFailure(id, error: error) }
            throw error
        }
    }

    func extract(source: ArchivePinnedSource, progress: @escaping FeatherArchiveIO.ProgressUpdate, isCancelled: @escaping FeatherArchiveIO.CancellationCheck) async throws {
        try await source.extract(to: _uniqueWorkDir, progress: progress, isCancelled: isCancelled)
        uniqueWorkDirPayload = _uniqueWorkDir.appendingPathComponent("Payload", isDirectory: true)
    }
    func prepareForPublication(isCancelled: @escaping @Sendable () -> Bool, progress: @escaping @Sendable (Int64,Int64)->Void) async throws {
        guard let dir = uniqueWorkDirPayload, let id = UUID(uuidString:_uuid) else { throw ImportInspection.Failure.invalidPayload }
        let app = try ImportInspection.application(in:dir)
        stagedApp = app
        manifestSHA256 = try await LibraryPayload.capture(app, id:id, signatureHint:ImportInspection.candidate(app), cancelled:isCancelled, progress:progress)
        captured = true
    }
    func addToDatabase() async throws {
        guard let app = stagedApp, let uuid=UUID(uuidString:_uuid), captured else { throw ImportInspection.Failure.invalidPayload }
        let metadata = try LibraryAppMetadata.read(app)
        try await MainActor.run {
            let storage = Storage.shared
            let row = Imported(context: storage.context)
            row.uuid = _uuid; row.source = _sourceProvenance?.sourceRepositoryURL; row.date = Date()
            row.identifier = metadata.identifier; row.name = metadata.displayName; row.icon = metadata.icon
            row.version = metadata.version
            do { try storage.context.save() } catch { storage.context.delete(row); throw error }
            if let provenance = _sourceProvenance {
                storage.addSourceMetadata(for: _uuid, kind: .imported, provenance: provenance)
            }
        }
        saved = true; LibraryPayload.published(uuid)
    }

    func clean() async throws {
        defer { _workspaceLease?.release() }
        defer { try? _fileManager.removeFileIfNeeded(at: _uniqueWorkDir) }
        if captured && !saved, let id=UUID(uuidString:_uuid) { try await LibraryPayload.abort(id) }
    }

}

private enum ImportedFileHandlerError: Error {
	case payloadNotFound
}
