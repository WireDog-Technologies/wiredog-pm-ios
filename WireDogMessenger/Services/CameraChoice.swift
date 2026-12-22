import AVFoundation
import UIKit

enum CameraChoice {
    /// Whether there is a camera on each side to switch between. A Mac has one, so there is nothing to switch.
    static var canFlip: Bool {
        // The iPad app on a Mac never offers it: its one camera is not a front and back pair, whatever the system lists.
        !ProcessInfo.processInfo.isiOSAppOnMac &&
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil
            && AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
    }

    /// The camera facing the way that is wanted, or else whichever camera there is. A Mac (the iPad app on a Mac) has only a
    /// front-facing camera, so asking for the back one must not mean "no camera".
    static func device(front: Bool) -> AVCaptureDevice? {
        let wanted: AVCaptureDevice.Position = front ? .front : .back
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: wanted)
            ?? AVCaptureDevice.default(for: .video)
            ?? AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video,
                                                position: .unspecified).devices.first
    }
}

/// Keeps a camera picture the right way up as the device or window turns. A phone's camera is mounted one way and a Mac's
/// (the iPad app on a Mac) another, so the picture's rotation is asked of the system instead of assumed.
@MainActor
final class PreviewRotation {
    private(set) var coordinator: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?

    /// A Mac's camera gives its picture a quarter turn from what the system reports, so it is turned back (found on a real
    /// Mac: the picture was sideways at the reported angle).
    private static var extraTurn: CGFloat { ProcessInfo.processInfo.isiOSAppOnMac ? 90 : 0 }

    /// The angle for a photo taken, so it comes out the right way up.
    var captureAngle: CGFloat? {
        coordinator.map { ($0.videoRotationAngleForHorizonLevelCapture + Self.extraTurn).truncatingRemainder(dividingBy: 360) }
    }

    func follow(device: AVCaptureDevice, layer: AVCaptureVideoPreviewLayer) {
        let made = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
        coordinator = made
        let apply: @MainActor () -> Void = { [weak layer] in
            let angle = (made.videoRotationAngleForHorizonLevelPreview + Self.extraTurn).truncatingRemainder(dividingBy: 360)
            if let connection = layer?.connection, connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
        apply()
        observation = made.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { _, _ in
            DispatchQueue.main.async { apply() }
        }
    }
}

/// A view that shows a camera's picture, and writes down (sizes and flags only) what it looks like when it lays out, so a
/// picture that doesn't show can be explained from the log.
class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private var lastReport = ""

    /// The camera to show. It is attached only while this view is on screen: SwiftUI can make a view more than once, and a
    /// copy that is never shown must not be the one the camera hands its picture to (the shown one stays black).
    var cameraSession: AVCaptureSession?
    /// Called when this view is on screen and attached, to set up what needs the layer's connection.
    var onAttached: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if previewLayer.session !== cameraSession { previewLayer.session = cameraSession }
            // A Mac's picture is shown whole; a phone's fills the screen.
            previewLayer.videoGravity = ProcessInfo.processInfo.isiOSAppOnMac ? .resizeAspect : .resizeAspectFill
            onAttached?()
        } else if previewLayer.session != nil {
            previewLayer.session = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let connection = previewLayer.connection
        let report = "\(Int(bounds.width))x\(Int(bounds.height)), in a window \(window != nil), hidden \(isHidden || layer.isHidden), "
            + "opacity \(layer.opacity), session \(previewLayer.session != nil), running \(previewLayer.session?.isRunning ?? false), "
            + "connection \(connection != nil), active \(connection?.isActive ?? false), enabled \(connection?.isEnabled ?? false), "
            + "angle \(Int(connection?.videoRotationAngle ?? -1)), mirrored \(connection?.isVideoMirrored ?? false)"
        guard report != lastReport else { return }
        lastReport = report
        AppLog.info("camera", "Preview view: \(report)")
    }
}
