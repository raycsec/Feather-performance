//
//  FRAppIconView.swift
//  Feather
//
//  Created by samara on 18.04.2025.
//

import SwiftUI
import ImageIO

enum FRIconAppearance: Int {
	case light = 0
	case dark = 1
}

final class FRIconCache {
	static let shared = FRIconCache()
	private init() {}

	private let cache = NSCache<NSString, UIImage>()

	private func key(url: URL, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) -> NSString {
		"\(url.path)#\(appearance.rawValue)#\(tint)#\(isTinted)#\(dynamic)" as NSString
	}

	func image(for url: URL, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) -> UIImage? {
		cache.object(forKey: key(url: url, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic))
	}

	func insert(_ image: UIImage, for url: URL, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) {
		cache.setObject(image, forKey: key(url: url, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic))
	}

	func invalidateAll() {
		cache.removeAllObjects()
	}
}

@MainActor
final class FRAppIconLoader: ObservableObject {
	@Published var image: UIImage?
	private var task: Task<Void, Never>?

	func load(bundleURL: URL, iconName: String?, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) {
		task?.cancel()
		let builtIn = bundleURL.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path
		let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
		let alternative = UIApplication.shared.alternateIconName ?? ""
		let bundledKey = "feather-preview-v1/\(version)/\(alternative)/\(appearance.rawValue)/\(tint)/\(isTinted)/\(dynamic)/\(UIDevice.current.systemVersion)"
		task = Task {
			let generated = await Task.detached(priority: .userInitiated) { () -> UIImage? in
				let cache = PublicPreviewCache.shared
				if builtIn {
					let bytes = await cache.image(category: .bundled, key: bundledKey) {
						guard let cg = iconTest(bundleURL)?.cgImage else { return nil }
						return Self.flatten(cg)
					}
					if let bytes, let image = UIImage(data: bytes) { return image }
				} else if !isTinted && !dynamic,
				          let source = PublicPreviewCache.libraryPNG(app: bundleURL, iconName: iconName,
						documents: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
					let key = "png-180-v1:" + PublicPreviewCache.digest(source)
					let bytes = await cache.image(category: .library, key: key) {
						guard let input = CGImageSourceCreateWithData(source as CFData, nil),
						      CGImageSourceGetType(input) as String? == "public.png",
						      let props = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any],
						      let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
						      let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
						      (1...4096).contains(w), (1...4096).contains(h), w*h <= 8_388_608,
						      let thumbnail = CGImageSourceCreateThumbnailAtIndex(input, 0, [
							kCGImageSourceCreateThumbnailFromImageAlways: true,
							kCGImageSourceThumbnailMaxPixelSize: 180,
							kCGImageSourceShouldCacheImmediately: true
						      ] as CFDictionary) else { return nil }
						return Self.flatten(thumbnail)
					}
					if let bytes, let image = UIImage(data: bytes) { return image }
				}
				// Unknown/tinted icon services and remote URLs do not feed the
				// Files cache. Preserve the existing in-memory fallback.
				if let image = FRIconCache.shared.image(for: bundleURL, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic) {
					return image
				}
				let image = iconTest(bundleURL)
				if let image { FRIconCache.shared.insert(image, for: bundleURL, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic) }
				return image
			}.value
			guard !Task.isCancelled else { return }
			self.image = generated
		}
	}

	/// Render pixels into fresh sRGB storage; never preserve EXIF, text chunks,
	/// web metadata, paths or an archive's original encoded payload.
	private nonisolated static func flatten(_ image: CGImage) -> Data? {
		let n = 180
		guard let space = CGColorSpace(name: CGColorSpace.sRGB),
		      let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n*4,
		                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
		ctx.interpolationQuality = .high
		ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(n), height: CGFloat(n)))
		guard let flat = ctx.makeImage() else { return nil }
		let data = NSMutableData()
		guard let out = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
		CGImageDestinationAddImage(out, flat, nil)
		guard CGImageDestinationFinalize(out) else { return nil }
		return data as Data
	}

	func cancel() {
		task?.cancel()
	}
}

struct FRAppIconView: View {
	private let app: AppInfoPresentable?
	private let size: CGFloat

	@Environment(\.colorScheme) private var colorScheme
	@StateObject private var loader = FRAppIconLoader()
	
	@AppStorage("Feather.userTintColor") private var selectedColorHex: String = "#848ef9"
	@AppStorage("Feather.shouldTintIcons") private var shouldTintIcons: Bool = false
	@AppStorage("Feather.shouldChangeIconsBasedOffStyle") private var shouldChangeIconsBasedOffStyle: Bool = false
	
	init(app: AppInfoPresentable? = nil, size: CGFloat = 87) {
		self.app = app
		self.size = size
	}

	private var appearance: FRIconAppearance {
		colorScheme == .dark ? .dark : .light
	}

	var body: some View {
		Group {
			if let image = loader.image {
				Image(uiImage: image)
					.appIconStyle(size: size)
			} else {
				Image("App_Unknown")
					.appIconStyle(size: size)
			}
		}
		.task(id: "\(appearance.rawValue)\(selectedColorHex)\(shouldTintIcons)\(shouldChangeIconsBasedOffStyle)") {
			_load()
		}
		.onDisappear {
			loader.cancel()
		}
	}
	
	private func _load() {
		let bundleURL: URL

		if let app {
			guard let url = Storage.shared.getAppDirectory(for: app) else { return }
			bundleURL = url
		} else {
			bundleURL = Bundle.main.bundleURL
		}

		loader.load(
			bundleURL: bundleURL,
			iconName: app?.icon,
			appearance: appearance,
			tint: selectedColorHex,
			isTinted: shouldTintIcons,
			dynamic: shouldChangeIconsBasedOffStyle
		)
	}

}
