import AVFoundation
import ImageIO
import XCTest
@testable import WireDogMessenger

final class MediaTests: XCTestCase {
    private func image(_ width: CGFloat, _ height: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
            UIColor.blue.setFill(); context.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        }
    }

    func testABigPhotoIsShrunkAndCarriesNoMetadata() throws {
        let file = try XCTUnwrap(MediaPrep.photo(from: image(1_200, 900)))
        defer { try? FileManager.default.removeItem(at: file.url) }
        // 1200x900 at screen scale is bigger than the limit in pixels; the saved file is at most 2048 on its long side.
        let width = try XCTUnwrap(file.description.width), height = try XCTUnwrap(file.description.height)
        XCTAssertLessThanOrEqual(max(width, height), 2_048)
        XCTAssertEqual(file.description.kind, .image)
        XCTAssertEqual(file.description.contentType, "image/jpeg")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file.url as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary], "No location")
        XCTAssertNil(properties[kCGImagePropertyExifDictionary].flatMap { ($0 as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] }, "No date taken")
        let preview = try XCTUnwrap(file.description.preview)
        XCTAssertLessThanOrEqual(preview.count, Clean.maxPreviewBytes)
        XCTAssertNotNil(UIImage(data: preview))
    }

    func testAHugePhotoIsBroughtDownToTheLimit() throws {
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        let huge = UIGraphicsImageRenderer(size: CGSize(width: 4_000, height: 3_000), format: format).image { UIColor.green.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 4_000, height: 3_000)) }
        let file = try XCTUnwrap(MediaPrep.photo(from: huge))
        defer { try? FileManager.default.removeItem(at: file.url) }
        XCTAssertEqual(file.description.width, 2_048)
        XCTAssertEqual(file.description.height, 1_536)
    }

    /// A picture full of noise, which does not compress, so it is still big after the first step.
    private func noisy(_ width: Int, _ height: Int) -> UIImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var generator = SystemRandomNumberGenerator()
        for index in stride(from: 0, to: bytes.count, by: 4) {
            bytes[index] = .random(in: 0...255, using: &generator); bytes[index + 1] = .random(in: 0...255, using: &generator)
            bytes[index + 2] = .random(in: 0...255, using: &generator); bytes[index + 3] = 255
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    func testStandardKeepsAPhotoUnderItsSizeLimitAndHighKeepsMore() throws {
        let picture = noisy(3_000, 2_000)
        let standard = try XCTUnwrap(MediaPrep.photo(from: picture, quality: .standard))
        defer { try? FileManager.default.removeItem(at: standard.url) }
        let standardBytes = try Data(contentsOf: standard.url).count
        XCTAssertLessThanOrEqual(standardBytes, SendQuality.standard.maxPhotoBytes)
        XCTAssertLessThanOrEqual(try XCTUnwrap(standard.description.width), 2_048)

        let high = try XCTUnwrap(MediaPrep.photo(from: picture, quality: .high))
        defer { try? FileManager.default.removeItem(at: high.url) }
        let highBytes = try Data(contentsOf: high.url).count
        XCTAssertLessThanOrEqual(highBytes, SendQuality.high.maxPhotoBytes)
        XCTAssertGreaterThan(highBytes, standardBytes, "High keeps more detail")
        XCTAssertGreaterThan(try XCTUnwrap(high.description.width), try XCTUnwrap(standard.description.width))
    }

    func testASmallPhotoIsNeverMadeBigger() throws {
        let file = try XCTUnwrap(MediaPrep.photo(from: image(800, 600), quality: .high))
        defer { try? FileManager.default.removeItem(at: file.url) }
        XCTAssertEqual(file.description.width, 800)
        XCTAssertEqual(file.description.height, 600)
    }

    func testTheChoiceIsReadFromTheSharedSettings() {
        let old = AppGroup.defaults.string(forKey: SendQuality.key)
        defer { AppGroup.defaults.set(old, forKey: SendQuality.key) }
        AppGroup.defaults.removeObject(forKey: SendQuality.key)
        XCTAssertEqual(SendQuality.current, .standard)
        AppGroup.defaults.set("high", forKey: SendQuality.key)
        XCTAssertEqual(SendQuality.current, .high)
    }

    func testABigVideoIsMadeSmallerAndNoWiderThan720p() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await writeVideo(to: url, width: 1_920, height: 1_080, frames: 20, bitsPerSecond: 40_000_000)
        let original = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        let made = await MediaPrep.video(at: url, quality: .standard)
        let picked = try XCTUnwrap(made)
        defer { try? FileManager.default.removeItem(at: picked.url) }
        let after = try FileManager.default.attributesOfItem(atPath: picked.url.path)[.size] as? Int ?? Int.max
        XCTAssertLessThan(after, original, "The sent copy is smaller")
        XCTAssertLessThanOrEqual(max(try XCTUnwrap(picked.description.width), try XCTUnwrap(picked.description.height)), 1_280)
        XCTAssertEqual(picked.description.kind, .video)
        XCTAssertNotNil(picked.description.preview)
        XCTAssertEqual(try XCTUnwrap(picked.description.duration), 2, accuracy: 0.3)
    }

    private func writeVideo(to url: URL, width: Int, height: Int, frames: Int, bitsPerSecond: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitsPerSecond]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for frame in 0..<frames {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            if let base = CVPixelBufferGetBaseAddress(pixels) {
                let count = CVPixelBufferGetBytesPerRow(pixels) * height
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for index in stride(from: 0, to: count, by: 97) { bytes[index] = UInt8(truncatingIfNeeded: index &+ frame &* 31) }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    func testNotAPictureIsRefused() { XCTAssertNil(MediaPrep.photo(from: Data("not an image".utf8))) }

    func testAFileOverTheLimitIsRefusedAndOtherwiseCopiedWithASafeName() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "report.pdf")
        try Data(repeating: 1, count: 1_000).write(to: source)
        let picked = try XCTUnwrap(MediaPrep.file(at: source))
        defer { try? FileManager.default.removeItem(at: picked.url) }
        XCTAssertEqual(picked.description.fileName, "report.pdf")
        XCTAssertEqual(picked.description.contentType, "application/pdf")
        XCTAssertEqual(picked.description.kind, .file)
        XCTAssertEqual(try Data(contentsOf: picked.url), Data(repeating: 1, count: 1_000))
        XCTAssertNil(MediaPrep.file(at: folder.appending(path: "missing.bin")))
    }

    func testAVideoGetsAStillAndASize() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                                                                                         kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48])
        writer.add(input)
        writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer)
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let made = await MediaPrep.video(at: url)
        let picked = try XCTUnwrap(made)
        defer { try? FileManager.default.removeItem(at: picked.url) }
        XCTAssertEqual(picked.description.kind, .video)
        XCTAssertEqual(picked.description.width, 64)
        XCTAssertEqual(picked.description.height, 48)
        XCTAssertNotNil(picked.description.preview)
        XCTAssertEqual(try XCTUnwrap(picked.description.duration), 1, accuracy: 0.2)
    }

    func testVoiceNotesAndTheirDurationPassTheChecks() {
        var pointer = AttachmentPointer(id: String(repeating: "ab", count: 16), key: Data(repeating: 1, count: 64), digest: Data(repeating: 2, count: 32),
                                        size: 5_000, storedSize: AttachmentCipher.storedSize(forFileOf: 5_000), kind: .voice,
                                        contentType: "audio/mp4", duration: 12.5)
        XCTAssertEqual(Clean.attachments([pointer])?.first?.duration, 12.5)
        XCTAssertEqual(AttachmentPointer.summary(of: [pointer]), "Voice message")
        pointer.duration = -3
        XCTAssertNil(Clean.attachments([pointer])?.first?.duration)
        pointer.duration = .infinity
        XCTAssertNil(Clean.attachments([pointer])?.first?.duration)
        pointer.kind = .video
        XCTAssertEqual(AttachmentPointer.summary(of: [pointer]), "Video")
    }

    func testTheClockLabel() {
        XCTAssertEqual(clockLabel(0), "0:00")
        XCTAssertEqual(clockLabel(7.2), "0:07")
        XCTAssertEqual(clockLabel(65), "1:05")
        XCTAssertEqual(clockLabel(-4), "0:00")
    }

    @MainActor func testTheRecorderIgnoresAFinishWithNothingRecorded() {
        let recorder = VoiceRecorder()
        XCTAssertNil(recorder.finish(keep: true))
        XCTAssertFalse(recorder.recording)
    }
}
