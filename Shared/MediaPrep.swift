import AVFoundation
import Photos
import UIKit
import UniformTypeIdentifiers

/// A file ready to be sent, and what to say about it.
struct PickedFile: Equatable {
    var url: URL
    var description: AttachmentDescription
}

/// Turns what the person picked into files ready to send. Photos are shrunk and re-saved, which also drops where
/// and when they were taken; files are copied as they are.
/// How much detail photos and videos keep when they are sent. Standard keeps files small (about 1.5 MB a photo, 720p
/// video at 2 Mbps), High keeps more (up to 4096 pixels and 3 MB a photo, 720p video at 4 Mbps). It is kept in the
/// shared settings so every part of the app reads the same choice, and it is only ever about this phone's sending.
enum SendQuality: String {
    case standard, high

    static let key = "sendQuality"
    static var current: SendQuality { AppGroup.defaults.string(forKey: key).flatMap(SendQuality.init(rawValue:)) ?? .standard }

    /// The longest side to try first, in pixels. Photos step down from here until the file is small enough.
    var startingSide: CGFloat { self == .high ? 4_096 : 2_048 }
    var maxPhotoBytes: Int { self == .high ? 3 * 1_048_576 : 1_572_864 }
    /// Video: the longest side allowed, and the video bits per second the file is held to.
    var videoLongestSide: CGFloat { 1_280 }
    var videoBitsPerSecond: Double { self == .high ? 4_000_000 : 2_000_000 }
    static let audioBitsPerSecond = 128_000.0
}

enum MediaPrep {
    /// The sizes a photo steps down through when it is still too big.
    static let sideSteps: [CGFloat] = [4_096, 3_072, 2_048, 1_600, 1_024, 768, 512]

    static func photo(from data: Data, quality: SendQuality = .current) -> PickedFile? {
        guard let image = UIImage(data: data) else { return nil }
        return photo(from: image, quality: quality)
    }

    static func photo(from image: UIImage, quality: SendQuality = .current) -> PickedFile? {
        // Start at the quality's size, then step down until the file fits its limit. The smallest step is accepted as it is.
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let top = min(longest, quality.startingSide)
        let steps = [top] + sideSteps.filter { $0 < top }
        var chosen: (jpeg: Data, drawn: UIImage, size: CGSize)?
        for (index, side) in steps.enumerated() {
            let scale = side / longest
            let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            guard let jpeg = drawn.jpegData(compressionQuality: 0.8) else { return nil }
            chosen = (jpeg, drawn, size)
            if jpeg.count <= quality.maxPhotoBytes || index == steps.count - 1 { break }
        }
        guard let chosen else { return nil }
        let jpeg = chosen.jpeg, drawn = chosen.drawn, size = chosen.size
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        guard (try? jpeg.write(to: url)) != nil else { return nil }
        return PickedFile(url: url, description: AttachmentDescription(
            kind: .image, contentType: "image/jpeg", fileName: nil, width: Int(size.width), height: Int(size.height),
            duration: nil, preview: tinyPreview(of: drawn)))
    }

    /// A link preview picture: 400 pixels on its longest side at most, as small a JPEG as keeps it clear. Nil if it can't be made small.
    static func linkImage(from image: UIImage) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, 400 / max(image.size.width, image.size.height))
        let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        for quality in stride(from: 0.7, through: 0.2, by: -0.1) {
            if let jpeg = drawn.jpegData(compressionQuality: quality), jpeg.count <= AvatarPhoto.maxBytes, AvatarPhoto.isValid(jpeg) { return jpeg }
        }
        return nil
    }

    /// A profile photo: the middle square, 192 pixels, as small a JPEG as keeps it clear. Nil if it can't be made.
    static func avatar(from image: UIImage) -> Data? {
        let side: CGFloat = 192
        let shortest = min(image.size.width, image.size.height)
        guard shortest > 0 else { return nil }
        let scale = side / shortest
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        for quality in stride(from: 0.8, through: 0.3, by: -0.1) {
            if let jpeg = drawn.jpegData(compressionQuality: quality), jpeg.count <= 24_000, AvatarPhoto.isValid(jpeg) { return jpeg }
        }
        return nil
    }

    /// A very small, very soft copy shown while the real one is fetched.
    static func tinyPreview(of image: UIImage) -> Data? {
        let width: CGFloat = 24
        let size = CGSize(width: width, height: max(1, (width * image.size.height / max(image.size.width, 1)).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return small.jpegData(compressionQuality: 0.4).flatMap { $0.count <= Clean.maxPreviewBytes ? $0 : nil }
    }

    /// A video from the library, made smaller on the way out: 720p at the quality's bit rate, so a long 4K clip does not
    /// fill the sender's storage, the receiver's, or the 45 day file store. A clip that is already small is sent as it is, and
    /// if the smaller copy can't be made the original goes (as long as it fits the limit). Nil if nothing fits the limit.
    static func video(at source: URL, quality: SendQuality = .current) async -> PickedFile? {
        let asset = AVURLAsset(url: source)
        let track = try? await asset.loadTracks(withMediaType: .video).first
        let natural = (try? await track?.load(.naturalSize)) ?? .zero
        let transform = (try? await track?.load(.preferredTransform)) ?? .identity
        let length = (try? await asset.load(.duration).seconds) ?? 0
        let originalSize = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int) ?? Int.max
        let shown = natural.applying(transform)
        let longestSide = max(abs(shown.width), abs(shown.height))

        // What a clip this long is allowed to weigh at this quality, with some room for the container.
        let allowed = length.isFinite && length > 0
            ? Int(length * (quality.videoBitsPerSecond + SendQuality.audioBitsPerSecond) / 8 * 1.15) : AttachmentCipher.maxFileBytes
        let alreadySmall = longestSide > 0 && longestSide <= quality.videoLongestSide && originalSize <= max(allowed, 1_000_000)

        var sending = source, outputSize = shown, copied = false
        if !alreadySmall, let smaller = await smallerVideo(of: asset, length: length, limit: allowed, quality: quality) {
            let smallerSize = (try? FileManager.default.attributesOfItem(atPath: smaller.path)[.size] as? Int) ?? Int.max
            if smallerSize < originalSize {
                sending = smaller; copied = true
                let made = AVURLAsset(url: smaller)
                if let t = try? await made.loadTracks(withMediaType: .video).first, let n = try? await t.load(.naturalSize) {
                    outputSize = n.applying((try? await t.load(.preferredTransform)) ?? .identity)
                }
            } else { try? FileManager.default.removeItem(at: smaller) }
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: sending.path)[.size] as? Int) ?? Int.max
        guard size <= AttachmentCipher.maxFileBytes else {
            if copied { try? FileManager.default.removeItem(at: sending) }
            return nil
        }
        if !copied {
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
            guard (try? FileManager.default.copyItem(at: source, to: copy)) != nil else { return nil }
            sending = copy
        }
        let still = await Self.still(of: AVURLAsset(url: sending))
        return PickedFile(url: sending, description: AttachmentDescription(
            kind: .video, contentType: "video/quicktime", fileName: nil,
            width: Int(abs(outputSize.width)) > 0 ? Int(abs(outputSize.width)) : nil, height: Int(abs(outputSize.height)) > 0 ? Int(abs(outputSize.height)) : nil,
            duration: length.isFinite ? length : nil, preview: still.flatMap(tinyPreview(of:))))
    }

    /// The video re-encoded at 720p at most, held to `limit` bytes. Nil if it can't be made.
    private static func smallerVideo(of asset: AVURLAsset, length: Double, limit: Int, quality: SendQuality) async -> URL? {
        let output = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else { return nil }
        session.shouldOptimizeForNetworkUse = true
        session.fileLengthLimit = Int64(min(max(limit, 1_000_000), AttachmentCipher.maxFileBytes - 5_000_000))
        do {
            if #available(iOS 18, *) { try await session.export(to: output, as: .mov) }
            else {
                session.outputURL = output
                session.outputFileType = .mov
                await session.export()
                guard session.status == .completed else { throw CocoaError(.fileWriteUnknown) }
            }
            return output
        } catch {
            try? FileManager.default.removeItem(at: output)
            return nil
        }
    }

    static func still(of asset: AVAsset) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1_024, height: 1_024)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: image)
    }

    /// Puts a picture or video from a message into the person's Photos. False when not allowed or it failed.
    static func saveToPhotos(_ url: URL, isVideo: Bool) async -> Bool {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) != .denied else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                if isVideo { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
                else { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url) }
            }
            return true
        } catch { return false }
    }

    /// A file from the Files app. Nil if it is over the limit or can't be read.
    static func file(at source: URL) -> PickedFile? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let size = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int) ?? Int.max
        guard size <= AttachmentCipher.maxFileBytes else { return nil }
        let name = Clean.fileName(source.lastPathComponent) ?? "file"
        let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
        guard (try? FileManager.default.copyItem(at: source, to: copy)) != nil else { return nil }
        let type = UTType(filenameExtension: source.pathExtension)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        let kind: AttachmentPointer.Kind = type?.conforms(to: .movie) == true ? .video : .file
        return PickedFile(url: copy, description: AttachmentDescription(kind: kind, contentType: mime.lowercased(), fileName: name,
                                                                         width: nil, height: nil, duration: nil, preview: nil))
    }
}
