import AVFoundation
import SwiftUI

/// Runs the camera and reports each QR code it sees.
final class QRScanner: NSObject, ObservableObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    enum State { case starting, running, denied, unavailable }

    @Published private(set) var state: State = .starting
    let session = AVCaptureSession()
    var onCode: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.wiredog.messenger.camera")
    private var lastCode = ""
    private var lastSeen = Date.distantPast

    /// Asks for camera access the first time, then starts.
    func start() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                AppLog.info("camera", "Access declined")
                state = .denied
                return
            }
        default:
            AppLog.info("camera", "Access is off")
            state = .denied
            return
        }
        guard configure() else {
            AppLog.error("camera", "No camera available")
            state = .unavailable
            return
        }
        queue.async { self.session.startRunning() }
        state = .running
    }

    func stop() {
        queue.async { self.session.stopRunning() }
    }

    private func configure() -> Bool {
        guard let device = CameraChoice.device(front: false),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach(session.removeInput)
        guard session.canAddInput(input) else { return false }
        session.addInput(input)

        if session.outputs.isEmpty {
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return false }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        return true
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let code = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        // The camera sees the same code many times a second.
        guard code != lastCode || Date().timeIntervalSince(lastSeen) > 2 else { return }
        lastCode = code
        lastSeen = Date()
        onCode?(code)
    }
}

/// The live picture from the camera.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    @MainActor final class Rotation { let follower = PreviewRotation() }
    func makeCoordinator() -> Rotation { Rotation() }

    typealias View = CameraPreviewView

    func makeUIView(context: Context) -> View {
        let view = View()
        view.cameraSession = session
        // Once it is on screen and attached, the picture follows how this camera is mounted.
        let follower = context.coordinator.follower
        view.onAttached = { [weak view] in
            guard let view, let device = (session.inputs.first as? AVCaptureDeviceInput)?.device else { return }
            follower.follow(device: device, layer: view.previewLayer)
        }
        return view
    }

    func updateUIView(_ uiView: View, context: Context) {}
}
