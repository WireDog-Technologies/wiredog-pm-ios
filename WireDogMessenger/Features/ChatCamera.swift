import AVFoundation
import UIKit
import PhotosUI
import SwiftUI

/// Runs the camera for taking a picture to send. The picture fills the whole screen, as it does in the phone's own
/// camera, instead of sitting in a box with black bars.
@MainActor @Observable
final class ChatCameraSession: NSObject, AVCapturePhotoCaptureDelegate {
    enum Access { case unknown, allowed, denied }

    private(set) var access: Access = .unknown
    private(set) var flashOn = false
    private(set) var frontCamera = false
    private(set) var capturing = false

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored private let output = AVCapturePhotoOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "chat.camera")
    @ObservationIgnored private var configured = false
    @ObservationIgnored private var onPhoto: ((UIImage) -> Void)?
    @ObservationIgnored var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private let follower = PreviewRotation()

    func start() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: access = .allowed
        case .notDetermined: access = await AVCaptureDevice.requestAccess(for: .video) ? .allowed : .denied
        default: access = .denied
        }
        guard access == .allowed else { return }
        if !configured { configure(front: false) }
        if let shown { updateRotation(shown) }
        let session = session
        queue.async { if !session.isRunning { session.startRunning() } }
    }

    func stop() {
        let session = session
        queue.async { if session.isRunning { session.stopRunning() } }
    }

    private func configure(front: Bool) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        for input in session.inputs { session.removeInput(input) }
        guard let device = CameraChoice.device(front: front),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        if !configured, session.canAddOutput(output) { session.addOutput(output) }
        configured = true
        frontCamera = front
    }

    func flip(previewLayer: AVCaptureVideoPreviewLayer) {
        let session = session
        let front = !frontCamera
        // Reconfigure off the main thread would race the flag, so it is quick and done here.
        configure(front: front)
        updateRotation(previewLayer)
        queue.async { if !session.isRunning { session.startRunning() } }
        Haptic.light()
    }

    func toggleFlash() { flashOn.toggle(); Haptic.light() }

    /// Whether the camera in use has a flash (a Mac's does not).
    var hasFlash: Bool { (session.inputs.first as? AVCaptureDeviceInput)?.device.hasFlash ?? true }

    /// The picture on screen is known to the camera, so a photo comes out the right way up.
    func attach(_ layer: AVCaptureVideoPreviewLayer) { shown = layer; updateRotation(layer) }
    @ObservationIgnored private var shown: AVCaptureVideoPreviewLayer?

    private func updateRotation(_ layer: AVCaptureVideoPreviewLayer) {
        guard let device = (session.inputs.first as? AVCaptureDeviceInput)?.device else { return }
        // Keeps the picture on screen the right way up, and gives the angle for a photo taken.
        follower.follow(device: device, layer: layer)
        rotation = follower.coordinator
    }

    func capture(_ done: @escaping (UIImage) -> Void) {
        guard !capturing, session.isRunning else { return }
        capturing = true
        onPhoto = done
        let settings = AVCapturePhotoSettings()
        if let device = (session.inputs.first as? AVCaptureDeviceInput)?.device, device.hasFlash {
            settings.flashMode = flashOn ? .on : .off
        }
        if let angle = follower.captureAngle, let connection = output.connection(with: .video),
           connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        Haptic.tap()
        output.capturePhoto(with: settings, delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photo.fileDataRepresentation().flatMap(UIImage.init(data:))
        Task { @MainActor in
            capturing = false
            let done = onPhoto
            onPhoto = nil
            if let image { done?(image) }
        }
    }
}

/// The live picture from the camera, filling its space edge to edge.
private struct ChatCameraPreview: UIViewRepresentable {
    let camera: ChatCameraSession
    let onLayer: (AVCaptureVideoPreviewLayer) -> Void

    typealias PreviewView = CameraPreviewView

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.cameraSession = camera.session
        // Handed over once it is on screen and attached, and after this update, not during it (changing state mid-update is
        // dropped).
        let layer = view.previewLayer
        view.onAttached = { DispatchQueue.main.async { onLayer(layer) } }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}
}

/// Full-screen camera: take a picture, flip, flash, or reach the photo library from the corner.
struct ChatCameraView: View {
    /// A picture taken, or pictures chosen from the library.
    /// Who the picture is for, shown on the preview.
    var recipient: String
    /// The pictures to send, with a message and whether they can be opened once.
    var onPictures: ([PickedFile], _ caption: String, _ viewOnce: Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera = ChatCameraSession()
    @State private var layer: AVCaptureVideoPreviewLayer?
    @State private var pickedItems: [PhotosPickerItem] = []
    /// A picture just taken, on its way to the preview where it gets a message before it is sent.
    @State private var captured: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.access == .denied {
                deniedView
            } else {
                ChatCameraPreview(camera: camera) { layer = $0; camera.attach($0) }
                    .ignoresSafeArea()
                    // A tap on the picture does nothing, but the whole screen belongs to it.
                    .accessibilityHidden(true)
            }
            VStack {
                topBar
                Spacer()
                bottomBar
            }
        }
        .task { await camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            pickedItems = []
            Task {
                // One picture chosen gets the same preview as one taken. Several go straight out.
                if items.count == 1, let data = try? await items[0].loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    captured = image
                    return
                }
                var files: [PickedFile] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self), let file = MediaPrep.photo(from: data) { files.append(file) }
                }
                guard !files.isEmpty else { return }
                onPictures(files, "", false)
                dismiss()
            }
        }
        .statusBarHidden(true)
        // The picture is looked at first: a message can go with it, and it can be set to be opened once.
        .fullScreenCover(isPresented: Binding(get: { captured != nil }, set: { if !$0 { captured = nil } })) {
            if let image = captured {
                PhotoPreview(asset: nil, picture: image, recipient: recipient,
                             onSend: { caption, once in
                                 guard let file = MediaPrep.photo(from: image) else { return }
                                 onPictures([file], caption, once)
                                 captured = nil
                                 dismiss()
                             },
                             onClose: { captured = nil })
            }
        }
    }

    private var topBar: some View {
        HStack {
            roundButton(.close, "Close") { dismiss() }
            Spacer()
            if !camera.frontCamera, camera.hasFlash {
                roundButton(camera.flashOn ? .flashOn : .flashOff, camera.flashOn ? "Flash on" : "Flash off") { camera.toggleFlash() }
            }
        }
        .padding(.horizontal, 20).padding(.top, 12)
    }

    private var bottomBar: some View {
        HStack {
            // The way to the photo library: the picture does not have to be a new one.
            PhotosPicker(selection: $pickedItems, maxSelectionCount: 30, matching: .images) {
                WDIcon(.image, 26)
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel("Choose from photos")
            Spacer()
            Button {
                camera.capture { image in captured = image }
            } label: {
                Circle().strokeBorder(.white, lineWidth: 4).frame(width: 78, height: 78)
                    .overlay { Circle().fill(.white).frame(width: 64, height: 64).opacity(camera.capturing ? 0.5 : 1) }
            }
            .disabled(camera.access != .allowed)
            .accessibilityLabel("Take picture")
            Spacer()
            if CameraChoice.canFlip {
                roundButton(.flipCamera, "Switch camera") { if let layer { camera.flip(previewLayer: layer) } }
                    .opacity(camera.access == .allowed ? 1 : 0.4)
            } else {
                // Nothing to switch to (a Mac has one camera): the space stays so the shutter stays in the middle.
                Color.clear.frame(width: 52, height: 52)
            }
        }
        .padding(.horizontal, 28).padding(.bottom, 28)
    }

    private func roundButton(_ icon: Icon, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            WDIcon(icon, 24)
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(.black.opacity(0.45), in: Circle())
        }
        .accessibilityLabel(label)
    }

    private var deniedView: some View {
        VStack(spacing: 14) {
            Text("Camera is off").wdFont(20, .semibold).foregroundStyle(.white)
            Text("Allow the camera for this app in Settings to take pictures. You can still choose one from your photos.")
                .wdFont(15).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .wdFont(16, .semibold).foregroundStyle(WD.blue)
        }
        .padding(32)
    }
}
