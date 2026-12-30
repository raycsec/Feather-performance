// Original Feather server by samara (2024), copyright © 2024 Lakr Aream.
// Originally licensed under GPL-3.0, modified for Feather.
// Modified here for scoped, local HTTPS transport (see repository LICENSE).
//
// Only immutable metadata crosses out of the caller's Core Data context.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct OTAMetadata: Sendable {
	let identifier: String
	let version: String
	let title: String

	init(app: AppInfoPresentable, bundleVersion: String?) throws {
		guard let id = app.identifier, !id.isEmpty, let version = bundleVersion ?? app.version, !version.isEmpty else {
			throw OTATransportError.metadata
		}
		self.identifier = id
		self.version = version
		self.title = app.name ?? id
	}

	static func endpoint(port: Int, token: String, asset: String) -> URL? {
		var c = URLComponents()
		c.scheme = "https"
		c.host = "localhost"
		c.port = port
		c.path = "/\(token)/\(asset)"
		return c.url
	}

	static func installURL(port: Int, token: String) throws -> URL {
		guard let manifest = endpoint(port: port, token: token, asset: "manifest.plist") else {
			throw OTATransportError.unavailable
		}
		var c = URLComponents()
		c.scheme = "itms-services"
		c.host = ""
		c.queryItems = [.init(name: "action", value: "download-manifest"), .init(name: "url", value: manifest.absoluteString)]
		guard let url = c.url else { throw OTATransportError.unavailable }
		return url
	}

	func manifest(port: Int, token: String) throws -> Data {
		let assets = try [("software-package", "app.ipa"), ("display-image", "small.png"), ("full-size-image", "large.png")]
			.map { (kind, path) -> [String: String] in
				guard let url = Self.endpoint(port: port, token: token, asset: path) else { throw OTATransportError.unavailable }
				return ["kind": kind, "url": url.absoluteString]
			}
		let info = ["bundle-identifier": identifier, "bundle-version": version, "kind": "software", "title": title]
		return try PropertyListSerialization.data(fromPropertyList: ["items": [["assets": assets, "metadata": info]]],
			format: .xml, options: 0)
	}

	// No user artwork/filenames or remote image URL in the manifest.
	static func icon(_ side: Int) throws -> Data {
		guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
			bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
			bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw OTATransportError.unavailable }
		context.setFillColor(red: 0.15, green: 0.41, blue: 0.67, alpha: 1)
		context.fill(CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
		let data = NSMutableData()
		guard let image = context.makeImage(),
		      let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
		else { throw OTATransportError.unavailable }
		CGImageDestinationAddImage(destination, image, nil)
		guard CGImageDestinationFinalize(destination) else { throw OTATransportError.unavailable }
		return data as Data
	}
}
