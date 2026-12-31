import Foundation
import ImageIO
import CoreGraphics

enum PreviewArtworkPixels {
    static func thumbnail(_ bytes:Data,mime:String) -> Data? {
        guard let source=CGImageSourceCreateWithData(bytes as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetCount(source)==1,CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetType(source) as String? == (mime=="image/png" ? "public.png" : "public.jpeg"),
              let properties=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w=(properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h=(properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...4096).contains(w),(1...4096).contains(h),w*h<=8_388_608,
              let thumb=CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:180,kCGImageSourceShouldCacheImmediately:true
              ] as CFDictionary) else {return nil}
        return flatten(thumb, width: thumb.width, height: thumb.height)
    }
	/// Render pixels into fresh sRGB storage; never preserve EXIF, text chunks,
	/// web metadata, paths or an archive's original encoded payload.
	static func flatten(_ image: CGImage, width:Int=180, height:Int=180) -> Data? {
        guard (1...180).contains(width),(1...180).contains(height) else {return nil}
		guard let space = CGColorSpace(name: CGColorSpace.sRGB),
		      let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width*4,
		                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
		ctx.interpolationQuality = .high
		ctx.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
		guard let flat = ctx.makeImage() else { return nil }
		let data = NSMutableData()
		guard let out = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
		CGImageDestinationAddImage(out, flat, nil)
		guard CGImageDestinationFinalize(out) else { return nil }
		return data as Data
	}
}
