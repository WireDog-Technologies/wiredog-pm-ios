import UIKit

/// The maths of choosing which part of a picture becomes a profile photo: a circle of a set size sits in the middle
/// of the screen, and the picture is zoomed and moved underneath it.
enum AvatarCrop {
    static let largestZoom: CGFloat = 6

    /// How many screen points one picture point takes up when the picture just fills the circle.
    static func fill(imageSize: CGSize, diameter: CGFloat) -> CGFloat {
        diameter / max(1, min(imageSize.width, imageSize.height))
    }

    /// Keeps the picture covering the whole circle: it can be moved only as far as its edge reaches the circle's.
    static func clamp(offset: CGSize, imageSize: CGSize, diameter: CGFloat, zoom: CGFloat) -> CGSize {
        let scale = fill(imageSize: imageSize, diameter: diameter) * zoom
        let limitX = max(0, (imageSize.width * scale - diameter) / 2)
        let limitY = max(0, (imageSize.height * scale - diameter) / 2)
        return CGSize(width: min(max(offset.width, -limitX), limitX), height: min(max(offset.height, -limitY), limitY))
    }

    static func clamp(zoom: CGFloat) -> CGFloat { min(max(zoom, 1), largestZoom) }

    /// The square of the picture, in the picture's own points, that is inside the circle.
    static func rect(imageSize: CGSize, diameter: CGFloat, zoom: CGFloat, offset: CGSize) -> CGRect {
        let zoom = clamp(zoom: zoom)
        let offset = clamp(offset: offset, imageSize: imageSize, diameter: diameter, zoom: zoom)
        let scale = fill(imageSize: imageSize, diameter: diameter) * zoom
        let side = diameter / scale
        let centerX = imageSize.width / 2 - offset.width / scale
        let centerY = imageSize.height / 2 - offset.height / scale
        return CGRect(x: centerX - side / 2, y: centerY - side / 2, width: side, height: side)
    }

    /// The chosen square as its own picture.
    static func cropped(_ image: UIImage, to rect: CGRect) -> UIImage? {
        let bounds = CGRect(origin: .zero, size: image.size)
        let area = rect.intersection(bounds)
        guard area.width >= 1, area.height >= 1 else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: area.width, height: area.height), format: format).image { _ in
            image.draw(at: CGPoint(x: -area.minX, y: -area.minY))
        }
    }

    /// A picture with its rotation built in and at most `side` points on its long edge, so the screen and the crop
    /// agree about what is up, and a large photo does not fill memory.
    static func prepared(_ image: UIImage, longestSide side: CGFloat = 2_048) -> UIImage {
        let scale = min(1, side / max(1, max(image.size.width, image.size.height)))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
