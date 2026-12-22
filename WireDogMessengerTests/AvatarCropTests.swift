import XCTest
@testable import WireDogMessenger

final class AvatarCropTests: XCTestCase {
    private let landscape = CGSize(width: 1_200, height: 800)
    private let d: CGFloat = 300

    func testAtNormalSizeTheCircleTakesTheMiddleSquare() {
        let r = AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: 1, offset: .zero)
        XCTAssertEqual(r.width, 800, accuracy: 0.01)
        XCTAssertEqual(r.height, 800, accuracy: 0.01)
        XCTAssertEqual(r.midX, 600, accuracy: 0.01)
        XCTAssertEqual(r.midY, 400, accuracy: 0.01)
    }

    func testZoomingInKeepsTheCentreAndShrinksTheSquare() {
        let two = AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: 2, offset: .zero)
        XCTAssertEqual(two.width, 400, accuracy: 0.01)
        XCTAssertEqual(two.midX, 600, accuracy: 0.01)
        let tooFar = AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: 50, offset: .zero)
        XCTAssertEqual(tooFar.width, 800 / AvatarCrop.largestZoom, accuracy: 0.01, "Zoom stops at the limit")
        let tooSmall = AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: 0.2, offset: .zero)
        XCTAssertEqual(tooSmall.width, 800, accuracy: 0.01, "It can never zoom out past filling the circle")
    }

    func testDraggingMovesTheSquareTheOtherWayAndNeverLeavesThePicture() {
        // Dragging the picture right shows more of its left.
        let moved = AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: 1, offset: CGSize(width: 100, height: 0))
        XCTAssertLessThan(moved.midX, 600)
        for zoom in [1, 1.5, 3, 6] as [CGFloat] {
            for offset in [CGSize(width: 9_999, height: 9_999), CGSize(width: -9_999, height: -9_999), CGSize(width: 40, height: -70)] {
                let r = AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: zoom, offset: offset)
                XCTAssertGreaterThanOrEqual(r.minX, -0.01)
                XCTAssertGreaterThanOrEqual(r.minY, -0.01)
                XCTAssertLessThanOrEqual(r.maxX, landscape.width + 0.01)
                XCTAssertLessThanOrEqual(r.maxY, landscape.height + 0.01)
            }
        }
    }

    func testAPortraitPictureCanOnlyMoveUpAndDownAtNormalSize() {
        let portrait = CGSize(width: 600, height: 1_000)
        XCTAssertEqual(AvatarCrop.clamp(offset: CGSize(width: 200, height: 100), imageSize: portrait, diameter: d, zoom: 1).width, 0, accuracy: 0.001)
        XCTAssertGreaterThan(AvatarCrop.clamp(offset: CGSize(width: 0, height: 5_000), imageSize: portrait, diameter: d, zoom: 1).height, 0)
        XCTAssertEqual(AvatarCrop.clamp(offset: CGSize(width: 0, height: 5_000), imageSize: portrait, diameter: d, zoom: 1).height, 100, accuracy: 0.01, "Shown at half size it is 500 tall: 100 spare above and below the 300 circle")
    }

    func testTheCroppedPictureIsTheChosenPart() throws {
        // Left half red, right half blue.
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        let image = UIGraphicsImageRenderer(size: landscape, format: format).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
            UIColor.blue.setFill(); context.fill(CGRect(x: 600, y: 0, width: 600, height: 800))
        }
        func colour(_ pic: UIImage) -> (r: UInt8, b: UInt8) {
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(pic.cgImage!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (pixel[0], pixel[2])
        }
        // Zoomed in and moved so the circle sits on the blue half.
        let rect = AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: 4, offset: CGSize(width: -400, height: 0))
        let blue = try XCTUnwrap(AvatarCrop.cropped(image, to: rect))
        XCTAssertGreaterThan(colour(blue).b, 200)
        XCTAssertLessThan(colour(blue).r, 60)
        let red = try XCTUnwrap(AvatarCrop.cropped(image, to: AvatarCrop.rect(imageSize: landscape, diameter: d, zoom: 4, offset: CGSize(width: 400, height: 0))))
        XCTAssertGreaterThan(colour(red).r, 200)
        // And it becomes a valid profile photo.
        XCTAssertNotNil(MediaPrep.avatar(from: blue).flatMap { AvatarPhoto.isValid($0) ? $0 : nil })
    }

    func testNothingToCropGivesNothing() {
        XCTAssertNil(AvatarCrop.cropped(UIImage(), to: CGRect(x: 0, y: 0, width: 10, height: 10)))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50)).image { _ in }
        XCTAssertNil(AvatarCrop.cropped(image, to: CGRect(x: 500, y: 500, width: 10, height: 10)))
    }

    func testALargePhotoIsBroughtDownBeforeCropping() {
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        let big = UIGraphicsImageRenderer(size: CGSize(width: 4_000, height: 3_000), format: format).image { UIColor.green.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 4_000, height: 3_000)) }
        let small = AvatarCrop.prepared(big)
        XCTAssertEqual(small.size.width, 2_048)
        XCTAssertEqual(small.size.height, 1_536)
        XCTAssertEqual(AvatarCrop.prepared(UIGraphicsImageRenderer(size: CGSize(width: 100, height: 50), format: format).image { _ in }).size.width, 100)
    }
}
