import ImageIO
import UIKit

/// Opens pictures that came from other people without trusting what they say they are. A file a few kilobytes long can
/// claim to be tens of thousands of pixels on a side and use all the memory the phone has, so the size is read first, and
/// only a reduced copy is ever made. Our own app never sends more than 4,096 pixels a side, so these limits only meet a
/// picture made by something else.
enum SafeImage {
    /// More than this many pixels in all, and a picture is not opened at all.
    static let maxPixels = 50_000_000
    /// The largest side shown full screen: the most our own app sends.
    static let fullScreenSide: CGFloat = 4_096
    /// The largest side shown in a chat.
    static let chatSide: CGFloat = 1_024
    /// A blurred preview is tiny. One bigger than this is not shown.
    static let previewSide = 128
    /// All the frames of a GIF together may use this much memory, as decoded pictures.
    static let gifBytes = 48_000_000

    /// How big the picture says it is, read without opening it.
    static func dimensions(_ source: CGImageSource, at index: Int = 0) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// A reduced copy of a picture in a file, no more than `maxSide` pixels on a side. Nil when it is too large to open, or
    /// is not a picture.
    static func load(url: URL, maxSide: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return reduced(source, maxSide: maxSide)
    }

    static func load(data: Data, maxSide: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return reduced(source, maxSide: maxSide)
    }

    /// Whether a file says it is a picture too big to open (as opposed to one that is simply damaged).
    static func isTooLarge(url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let size = dimensions(source) else { return false }
        return size.width * size.height > maxPixels
    }

    /// The small blurred picture that shows before a photo is fetched.
    static func preview(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let size = dimensions(source),
              max(size.width, size.height) <= previewSide else { return nil }
        return reduced(source, maxSide: CGFloat(previewSide))
    }

    private static func reduced(_ source: CGImageSource, maxSide: CGFloat) -> UIImage? {
        guard let size = dimensions(source), size.width * size.height <= maxPixels else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
