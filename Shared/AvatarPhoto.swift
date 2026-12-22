import Foundation
import ImageIO

/// What a profile photo may be when it comes from another phone: a small JPEG, nothing else.
enum AvatarPhoto {
    static let maxBytes = 32 * 1024
    static let largestSide = 512

    static func isValid(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
              (CGImageSourceGetType(source) as String?) == "public.jpeg",
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...largestSide).contains(width), (1...largestSide).contains(height) else { return false }
        return true
    }
}

extension Clean {
    static func avatar(_ data: Data?) -> Data? { data.flatMap { AvatarPhoto.isValid($0) ? $0 : nil } }
}
