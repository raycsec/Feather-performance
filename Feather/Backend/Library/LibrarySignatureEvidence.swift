// Optional display metadata from the existing structural probe. No trust decision,
// certificate material, executable contents or device-install history is stored here.
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum LibrarySignatureEvidence: UInt8, Sendable {
	case unknown = 0, candidate = 1, missingProfile = 2, notCandidate = 3, incompleteMetadata = 4
	static let file = "Feather-signature-evidence-v1"

	/// open(2) on regular private projection bytes ONLY. A marker in a
	/// user-editable Files folder is never passed here. Candidate is supplied
	/// from the existing, separate, exact-version positive hint and NEVER
	/// decoded from the evidence file (even if that file contains 1).
	static func read(directory: URL, candidate: Bool) -> Self {
		let path = directory.appendingPathComponent(file)
		return path.withUnsafeFileSystemRepresentation { p in
			guard let p else { return .unknown }
			let fd = open(p, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
			guard fd >= 0 else { return errno == ENOENT && candidate ? .candidate : .unknown }
			defer { close(fd) }
			var st = stat(), byte: UInt8 = 0
			guard !candidate, fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
				  st.st_nlink == 1, st.st_size == 1, pread(fd, &byte, 1, 0) == 1,
				  let evidence = Self(rawValue: byte), evidence != .candidate else { return .unknown }
			return evidence
		}
	}

	/// Nothing in a failed/indeterminate inspection is published until a
	/// complete projection commits. Only the existing marker represents a candidate.
	func writeNegative(to directory: URL) throws {
		guard self == .missingProfile || self == .notCandidate || self == .incompleteMetadata else { return }
		try Data([rawValue]).write(to: directory.appendingPathComponent(Self.file), options: .withoutOverwriting)
	}
}
