// One in-flight open. An inaccessible store is not evidence of an empty library.
import Foundation

struct LibraryOpenProblem: Error, Equatable, Sendable {
	enum Kind: String, Sendable { case locked, full, missing, identity, invalid, unavailable }
	let kind: Kind
	let code: Int?
	init(_ kind: Kind, code: Int? = nil) { self.kind = kind; self.code = code }

	static func classify(_ error: Error) -> Self {
		if let known = error as? Self { return known }
		var next: NSError? = error as NSError
		let original = next?.code
		// Only stable numeric codes are exposed, never a provider path, userInfo or SQL.
		for _ in 0..<6 {
			guard let issue = next else { break }
			if (issue.domain == NSCocoaErrorDomain && issue.code == CocoaError.fileWriteOutOfSpace.rawValue)
				|| (issue.domain == NSPOSIXErrorDomain && issue.code == Int(ENOSPC))
				|| (issue.domain == "NSSQLiteErrorDomain" && issue.code & 0xff == 13) {
				return Self(.full, code: issue.code)
			}
			next = issue.userInfo[NSUnderlyingErrorKey] as? NSError
		}
		return Self(.unavailable, code: original)
	}
}

struct LibraryOpenGate {
	enum Phase: Equatable { case closed, opening(UUID), unavailable(LibraryOpenProblem), ready }
	enum Trigger { case launch, unlock, userRetry }
	private(set) var phase: Phase = .closed
	var ready: Bool { phase == .ready }

	mutating func request(_ trigger: Trigger, protected: Bool) -> UUID? {
		switch (phase, trigger) {
		case (.closed, .launch), (.unavailable, .userRetry): break
		case let (.unavailable(problem), .unlock) where problem.kind == .locked: break
		default: return nil
		}
		guard protected else { phase = .unavailable(.init(.locked)); return nil }
		let token = UUID(); phase = .opening(token); return token
	}

	mutating func finish(_ token: UUID, result: Result<Void, LibraryOpenProblem>, protected: Bool) {
		guard phase == .opening(token) else { return }
		switch result {
		case .success: phase = protected ? .ready : .unavailable(.init(.locked))
		case let .failure(problem):
			phase = .unavailable(!protected && problem.kind == .unavailable ? .init(.locked) : problem)
		}
	}
}
