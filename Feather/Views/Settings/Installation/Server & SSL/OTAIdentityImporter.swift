// Import only two explicitly selected PEMs, never a directory or a URL from the network.
import Darwin
import Foundation

enum OTAIdentityImporter {
	private static let maxPEMBytes = 256 * 1024
	private enum Failure: Error { case unreadable, tooLarge, unsafeDestination }
	private static let fm = FileManager.default

	private static func read(_ source: URL) throws -> Data {
		guard source.isFileURL else { throw Failure.unreadable }
		let access = source.startAccessingSecurityScopedResource()
		defer { if access { source.stopAccessingSecurityScopedResource() } }
		var result: Result<Data, Error>?
		var coordinationError: NSError?
		NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
			result = Result {
				let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
				guard fd >= 0 else { throw Failure.unreadable }
				let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
				defer { try? handle.close() }
				var status = stat()
				guard fstat(fd, &status) == 0, (status.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), status.st_size > 0
				else { throw Failure.unreadable }
				guard status.st_size <= Int64(maxPEMBytes) else { throw Failure.tooLarge }
				var data = Data()
				while let chunk = try handle.read(upToCount: min(65536, maxPEMBytes - data.count + 1)), !chunk.isEmpty {
					data.append(chunk)
					guard data.count <= maxPEMBytes else { throw Failure.tooLarge }
				}
				guard data.count == Int(status.st_size) else { throw Failure.unreadable }
				return data
			}
		}
		if let coordinationError { throw coordinationError }
		guard let result else { throw Failure.unreadable }
		return try result.get()
	}

	static func replace(chain: URL, privateKey: URL) throws {
		let destination = try OTAIdentity.directory()
		let parent = destination.deletingLastPathComponent()
		try fm.createDirectory(at: parent, withIntermediateDirectories: true,
		                       attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
		var stage = parent.appendingPathComponent(".ota-import-" + UUID().uuidString, isDirectory: true)
		try fm.createDirectory(at: stage, withIntermediateDirectories: false,
		                       attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.complete])
		defer { try? fm.removeItem(at: stage) }
		var attributes = URLResourceValues()
		attributes.isExcludedFromBackup = true
		try stage.setResourceValues(attributes)
		for (source, name) in [(chain, "chain.pem"), (privateKey, "private-key.pem")] {
			let file = stage.appendingPathComponent(name)
			try read(source).write(to: file, options: [.withoutOverwriting, .completeFileProtection])
			try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
		}
		try OTAIdentity.validate(directory: stage)
		// Atomically publish the already-validated pair on the same private volume.
		// If either the validation or the rename fails the previous directory remains intact.
		try OTAIdentity.synchronized {
			if renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
				guard errno == EEXIST,
				      let values = try? destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
				      values.isDirectory == true, values.isSymbolicLink == false,
				      renamex_np(stage.path, destination.path, UInt32(RENAME_SWAP)) == 0
				else { throw Failure.unsafeDestination }
			}
		}
	}
}
