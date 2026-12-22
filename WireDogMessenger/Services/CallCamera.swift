import AVFoundation
import LiveKitWebRTC
import UIKit

/// The one camera a call uses, shared by every connection in it (a group call has several, and a camera can only be
/// opened once). The connections each send what it captures. Capture stops when the last connection lets go, and can be
/// paused, for instance while the app is in the background and iOS would stop the camera anyway.
@MainActor
final class CallCamera {
    static let shared = CallCamera()

    private lazy var source: LKRTCVideoSource = WebRTCCallMedia.factory.videoSource()
    private var capturer: LKRTCCameraVideoCapturer?
    private var users = 0
    private var front = true
    private var capturing = true
    private(set) var paused = false
    /// What this phone's own preview draws.
    private var preview: LKRTCVideoTrack?
    private var previewRenderers: [LKRTCVideoRenderer] = []

    /// Told when iOS takes the camera away (the app went to the background without a floating window) and gives it back.
    var onInterruption: ((Bool) -> Void)?
    private var observing = false

    private init() {}

    /// Whether the camera can keep running while the app is in a floating window (iOS 16 and later; no special permission).
    var survivesBackground: Bool { capturer?.captureSession.isMultitaskingCameraAccessSupported ?? false }

    private func observe(_ session: AVCaptureSession) {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int) ?? -1
                AppLog.info("call", "Camera taken away by iOS, reason \(reason)")
                self?.noteInterruption()
                self?.onInterruption?(true)
            }
        }
        center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A camera that keeps being taken away and handed back is not started again for a while: starting it
                // is what makes iOS take it away again.
                if self.flapping { AppLog.info("call", "Camera given back, but it keeps being taken away: waiting"); return }
                AppLog.info("call", "Camera given back")
                self.onInterruption?(false)
            }
        }
    }

    /// Times of the latest times iOS took the camera away.
    private var interruptions: [Date] = []
    private var flapping = false

    private func noteInterruption() {
        let now = Date()
        interruptions = interruptions.filter { now.timeIntervalSince($0) < 4 } + [now]
        guard interruptions.count >= 4, !flapping else { return }
        flapping = true
        AppLog.error("call", "The camera is being taken away over and over")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            self?.flapping = false
            self?.interruptions = []
        }
    }

    /// A connection starts using the camera. `capture: false` (tests) keeps the real camera closed.
    func acquire(capture: Bool) -> LKRTCVideoTrack {
        users += 1
        capturing = capture
        if users == 1, capture, !paused { start() }
        return WebRTCCallMedia.factory.videoTrack(with: source, trackId: "video-\(UUID().uuidString.prefix(8))")
    }

    func release() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        stop()
        paused = false
        preview = nil
        previewRenderers = []
    }

    /// While paused nothing is captured, so other people see a still picture or a "camera paused" message, not a stale frame.
    func setPaused(_ paused: Bool) {
        guard self.paused != paused else { return }
        self.paused = paused
        if paused { stop() } else if users > 0, capturing { start() }
    }

    func flip() {
        front.toggle()
        guard users > 0, capturing, !paused else { return }
        stop()
        start()
    }

    func show(in renderer: LKRTCVideoRenderer) {
        if preview == nil { preview = WebRTCCallMedia.factory.videoTrack(with: source, trackId: "preview") }
        previewRenderers.append(renderer)
        preview?.add(renderer)
    }

    private func start() {
        let capturer = self.capturer ?? LKRTCCameraVideoCapturer(delegate: source)
        self.capturer = capturer
        // With the "multitasking camera access" entitlement the camera can stay on in Picture in Picture; without it
        // iOS ends the capture in the background, which is why the app pauses it first.
        if capturer.captureSession.isMultitaskingCameraAccessSupported { capturer.captureSession.isMultitaskingCameraAccessEnabled = true }
        observe(capturer.captureSession)
        let devices = LKRTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first(where: { $0.position == (front ? .front : .back) }) ?? devices.first,
              let format = LKRTCCameraVideoCapturer.supportedFormats(for: device).first(where: {
                  CMVideoFormatDescriptionGetDimensions($0.formatDescription).width >= 640
              }) ?? LKRTCCameraVideoCapturer.supportedFormats(for: device).first else { return }
        capturer.startCapture(with: device, format: format, fps: 24)
    }

    private func stop() { capturer?.stopCapture() }
}
