import AVKit
import CoreMedia
import LiveKitWebRTC
import UIKit

/// Keeps a video call's picture on screen, in a small floating window, when the person leaves the app. It is set up once
/// the call's video is on screen and starts by itself when the app goes to the background. The window shows the other
/// person's video; tapping it returns to the call.
@MainActor
final class CallPictureInPicture: NSObject, AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private let content = AVPictureInPictureVideoCallViewController()
    private let renderer = SampleBufferVideoView()

    func attach(to sourceView: UIView, manager: CallManager) {
        guard AVPictureInPictureController.isPictureInPictureSupported(), controller == nil else { return }
        renderer.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(renderer)
        NSLayoutConstraint.activate([
            renderer.leadingAnchor.constraint(equalTo: content.view.leadingAnchor),
            renderer.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
            renderer.topAnchor.constraint(equalTo: content.view.topAnchor),
            renderer.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),
        ])
        content.preferredContentSize = CGSize(width: 720, height: 1280)
        manager.showRemoteVideo(in: renderer)
        let source = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: sourceView, contentViewController: content)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.delegate = self
        self.controller = controller
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        AppLog.info("call", "Picture in Picture started")
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: any Error) {
        AppLog.error("call", "Picture in Picture could not start: \((error as NSError).code)")
    }
}

/// Draws video frames through the system's own video layer. A Metal view stops drawing when the app is in the background,
/// which is exactly when the floating window is the only thing showing the call; a sample buffer layer keeps drawing.
final class SampleBufferVideoView: UIView, LKRTCVideoRenderer {
    private let displayLayer = AVSampleBufferDisplayLayer()
    private var lastRotation: LKRTCVideoRotation?
    /// How many quarter turns the picture is turned to stand upright (main thread only).
    private var quarterTurns = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        displayLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(displayLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeLayer()
    }

    /// A picture turned a quarter needs a layer of the swapped size, turned, so that after the turn it fills the view
    /// exactly. (Turning a layer of the view's own size leaves bars at the top and bottom.)
    private func placeLayer() {
        let turned = quarterTurns % 2 == 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.bounds = CGRect(origin: .zero, size: turned ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        displayLayer.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2))
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let frame, let pixelBuffer = Self.pixelBuffer(from: frame.buffer) else { return }
        if frame.rotation != lastRotation {
            lastRotation = frame.rotation
            let turns: Int
            switch frame.rotation {
            case ._90: turns = 1
            case ._180: turns = 2
            case ._270: turns = 3
            default: turns = 0
            }
            DispatchQueue.main.async { [weak self] in
                self?.quarterTurns = turns
                self?.placeLayer()
            }
        }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format) == noErr,
              let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        // Show it now, whatever its time stamp says.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if displayLayer.status == .failed { displayLayer.flush() }
        displayLayer.enqueue(sample)
    }

    /// Frames from the hardware decoder already are pixel buffers. Others are copied into one.
    private static func pixelBuffer(from buffer: LKRTCVideoFrameBuffer) -> CVPixelBuffer? {
        if let native = buffer as? LKRTCCVPixelBuffer { return native.pixelBuffer }
        let i420 = buffer.toI420()
        let width = Int(i420.width), height = Int(i420.height)
        var output: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:]]
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, attributes as CFDictionary, &output) == kCVReturnSuccess,
              let output else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let yPlane = CVPixelBufferGetBaseAddressOfPlane(output, 0), let uvPlane = CVPixelBufferGetBaseAddressOfPlane(output, 1) else { return nil }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(output, 0), uvStride = CVPixelBufferGetBytesPerRowOfPlane(output, 1)
        for row in 0..<height { memcpy(yPlane + row * yStride, i420.dataY + row * Int(i420.strideY), width) }
        let chromaWidth = (width + 1) / 2, chromaHeight = (height + 1) / 2
        for row in 0..<chromaHeight {
            let target = (uvPlane + row * uvStride).assumingMemoryBound(to: UInt8.self)
            let u = i420.dataU + row * Int(i420.strideU), v = i420.dataV + row * Int(i420.strideV)
            for column in 0..<chromaWidth { target[column * 2] = u[column]; target[column * 2 + 1] = v[column] }
        }
        return output
    }
}
