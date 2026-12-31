// Original Feather server by samara (2024), copyright © 2024 Lakr Aream.
// Originally licensed under GPL-3.0, modified for Feather.
// Modified here for scoped, local HTTPS transport (see repository LICENSE).
//
// A scoped, loopback-only OTA handoff. No result from this server is proof
// of device receipt, app verification, user approval, or installation.
import Foundation
import Vapor

final class ServerInstaller: @unchecked Sendable {
	typealias Progress = @MainActor @Sendable (Int64, Int64) -> Void
	typealias Notice = @MainActor @Sendable () -> Void

	let installURL: URL
	private let payload: OTAPayload
	private let progress: Progress
	private let delivered: Notice
	private let expired: Notice
	private let invalidated: Notice
	private let lifecycle = NSLock()
	private var server: Application?
	private let loops: MultiThreadedEventLoopGroup
	private let timer: DispatchSourceTimer
	@MainActor private var lastSent: Int64 = 0
	@MainActor private var reportedDelivery = false

	@MainActor static func start(
		app: AppInfoPresentable, packageURL: URL?, bundleVersion: String? = nil, byteSource: (any OTAByteSource)? = nil, progress: @escaping Progress,
		delivered: @escaping Notice, expired: @escaping Notice, invalidated: Notice? = nil
	) async throws -> ServerInstaller {
		let metadata = try OTAMetadata(app: app, bundleVersion: bundleVersion)
		let session = try await Task.detached(priority: .userInitiated) {
			try ServerInstaller(metadata: metadata, packageURL: packageURL, byteSource: byteSource,
				progress: progress, delivered: delivered, expired: expired, invalidated: invalidated)
		}.value
		if Task.isCancelled {
			session.close()
			throw CancellationError()
		}
		return session
	}

	convenience init(
		app: AppInfoPresentable, packageURL: URL, bundleVersion: String? = nil, progress: @escaping Progress,
		delivered: @escaping Notice, expired: @escaping Notice
	) throws {
		try self.init(metadata: OTAMetadata(app: app, bundleVersion: bundleVersion), packageURL: packageURL,
			progress: progress, delivered: delivered, expired: expired)
	}

	private init(
		metadata: OTAMetadata, packageURL: URL?, byteSource: (any OTAByteSource)? = nil, progress: @escaping Progress,
		delivered: @escaping Notice, expired: @escaping Notice, invalidated: Notice? = nil
	) throws {
		let tls = try OTAIdentity.configuration(in: OTAIdentity.directory())
		// Recheck headroom/thermal/low-power and recent warnings before each bulk read.
		let payload: OTAPayload
		if let byteSource, packageURL == nil { payload = try OTAPayload(source: byteSource, hasHeadroom:{ !FeatherMemoryBudget.current().constrained }) }
		else if let packageURL, byteSource == nil { payload = try OTAPayload(url: packageURL, hasHeadroom:{ !FeatherMemoryBudget.current().constrained }) }
		else {throw OTATransportError.unavailable}
		let token = UUID().uuidString.lowercased()
		let small = try OTAMetadata.icon(57), large = try OTAMetadata.icon(512)
		// Own one loop so timed-out, non-reading clients cannot outlive
		// their session on a process-wide singleton after graceful shutdown.
		let loops = MultiThreadedEventLoopGroup(numberOfThreads: 1)
		let app = Application(.production, .shared(loops))
		self.loops = loops
		self.payload = payload
		self.progress = progress
		self.delivered = delivered
		self.expired = expired
		self.invalidated = invalidated ?? expired
		// No request logging or telemetry: routes contain an ephemeral capability.
		app.logger.logLevel = .critical
		app.middleware = .init()
		app.http.server.configuration = .init(hostname: "127.0.0.1", port: 0, backlog: 8,
			requestDecompression: .disabled, supportPipelining: false, supportVersions: [.one],
			tlsConfiguration: tls, reportMetrics: false, logger: app.logger, shutdownTimeout: .seconds(2))
		app.routes.defaultMaxBodySize = "1kb"
		app.get(.catchall) { _ in Response(status: .notFound) }
		let base = app.grouped(.constant(token))
		base.get("manifest.plist") { req -> Response in
			guard payload.snapshot.open, let port = req.application.http.server.shared.localAddress?.port,
			      let data = try? metadata.manifest(port: port, token: token) else { return Response(status: .gone) }
			return Self.asset(data, mime: "text/xml")
		}
		base.get("small.png") { _ in payload.snapshot.open ? Self.asset(small, mime: "image/png") : Response(status: .gone) }
		base.get("large.png") { _ in payload.snapshot.open ? Self.asset(large, mime: "image/png") : Response(status: .gone) }
		base.get("app.ipa") { req in Self.respond(req, payload: payload, token: token) }
		do {
			try app.server.start()
			guard let port = app.http.server.shared.localAddress?.port, port > 0 else { throw OTATransportError.unavailable }
			self.installURL = try OTAMetadata.installURL(port: port, token: token)
		} catch {
			app.server.shutdown()
			app.shutdown()
			try? loops.syncShutdownGracefully()
			throw OTATransportError.unavailable
		}
		self.server = app
		self.timer = DispatchSource.makeTimerSource(queue: .main)
		timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(25))
		timer.setEventHandler { [weak self] in
			MainActor.assumeIsolated { self?.poll() }
		}
		timer.resume()
	}

	private static func asset(_ data: Data, mime: String) -> Response {
		Response(status: .ok, headers: ["Content-Type": mime, "Cache-Control": "no-store"], body: .init(data: data))
	}

	private static func respond(_ req: Request, payload: OTAPayload, token: String) -> Response {
		let etag = "\"\(token)\""
		let values = req.headers["Range"]
		var headers: HTTPHeaders = ["Content-Type": "application/octet-stream",
			"Cache-Control": "no-store", "Accept-Ranges": "bytes", "ETag": etag]
		do {
			guard values.count <= 1 else { throw OTATransportError.invalidRange }
			let validator = req.headers.first(name: "If-Range")
			let rangeHeader = validator == nil || validator == etag ? values.first : nil
			let span = try OTARange.parse(rangeHeader, size: payload.size)
			let transfer = try payload.admit(span)
			if rangeHeader != nil {
				headers.add(name: "Content-Range", value: "bytes \(span.lowerBound)-\(span.upperBound - 1)/\(payload.size)")
			}
			// Vapor forwards HEAD to this GET route and suppresses the body.
			let length=Int(span.upperBound-span.lowerBound)
			headers.add(name:"Content-Length",value:String(length))
			let body = Response.Body(asyncStream: { writer in
				do {
					try await transfer.stream(write: { data in
						try await writer.write(.buffer(ByteBufferAllocator().buffer(bytes: data)))
					}, finish: { try await writer.write(.end) })
				} catch {
					// Socket failure is retryable. A verified-source failure has
					// already closed all admission. Never leak provider paths.
					try await writer.write(.error(OTATransportError.unavailable))
				}
			}, count: length)
			return Response(status: rangeHeader == nil ? .ok : .partialContent, headers: headers, body: body)
		} catch OTATransportError.busy {
			return Response(status: .serviceUnavailable, headers: ["Retry-After": "1"])
		} catch OTATransportError.closed {
			return Response(status: .gone)
		} catch {
			return Response(status: .rangeNotSatisfiable, headers: ["Content-Range": "bytes */\(payload.size)"])
		}
	}

	func claimSystemPrompt() -> Bool { payload.claimSystemPrompt() }

	@MainActor private func poll() {
		let snapshot = payload.snapshot
		if snapshot.invalidated {close(); invalidated(); return}
		guard snapshot.open else {return}
		if snapshot.sent != lastSent {
			lastSent = snapshot.sent
			progress(snapshot.sent, payload.size)
		}
		if snapshot.delivered && !reportedDelivery {
			reportedDelivery = true
			delivered()
		}
		if payload.expireIfNeeded() {
			close()
			expired()
		}
	}

	// Idempotent; closes admission immediately; Vapor drains on a worker
	// (not on a NIO event loop or the UI). Never unlinks a caller's IPA.
	func close() {
		lifecycle.lock()
		let app = server
		server = nil
		lifecycle.unlock()
		guard let app else { return }
		payload.close()
		timer.cancel()
		DispatchQueue.global(qos: .utility).async { [loops] in
			app.server.shutdown()
			app.shutdown()
			try? loops.syncShutdownGracefully()
		}
	}
	deinit { close() }
}
