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
        try await MainActor.run {
            guard let b = Bundle(url: app), let id = b.bundleIdentifier else { throw ImportInspection.Failure.invalidPayload }
            let storage = Storage.shared
            let row = Imported(context: storage.context)
            row.uuid = _uuid; row.source = _sourceProvenance?.sourceRepositoryURL; row.date = Date()
            row.identifier = id; row.name = b.name.isEmpty ? id : b.name; row.icon = b.iconFileName
            row.version = b.version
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
