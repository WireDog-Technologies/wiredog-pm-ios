import AVFoundation
import Network
import UIKit

/// Connects the app's call manager to the phone: Apple's call screen, the real audio and video, the microphone and
/// camera permissions, and the ring that can wake a locked or closed phone. Done as the app launches, because a ring
/// can be what launches it.
@MainActor
enum CallSetup {
    static func install(_ model: AppModel = AppConfig.shared) {
        model.callManager.platform = CallKitPlatform()
        model.callManager.makeMedia = { WebRTCCallMedia() }
        model.callManager.onVideoRequest = { name in MainActor.assumeIsolated { model.videoRequestAlert(from: name) } }
        model.callManager.onVideoRequestCancelled = { MainActor.assumeIsolated { model.videoRequestCancelled() } }
        model.callManager.onInboxNeeded = { needed in MainActor.assumeIsolated { model.setCallInbox(needed) } }
        model.callManager.permissions = { video in
            guard await AVAudioApplication.requestRecordPermission() else { return false }
            if video, await !AVCaptureDevice.requestAccess(for: .video) { return false }
            return true
        }
        let receiver = VoIPPushReceiver.shared
        receiver.onToken = { token in MainActor.assumeIsolated { model.voipTokenArrived(token) } }
        // Every ring is reported as a call straight away; the call's message turns it into the real one.
        receiver.onRing = { finish in
            MainActor.assumeIsolated {
                AppLog.info("call", "A ring arrived from Apple")
                model.callManager.ringArrived { await model.checkInbox() }
                finish()
            }
        }
        receiver.start()
        // Earbuds in or out, the loudspeaker chosen, a route picked from the system's list: the call screen follows.
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? Int) ?? -1
            MainActor.assumeIsolated { model.callManager.audioRouteChanged(reason: reason) }
        }
        CallCamera.shared.onInterruption = { interrupted in MainActor.assumeIsolated { model.callManager.cameraInterrupted(interrupted) } }
        CallNetworkWatcher.shared.start { MainActor.assumeIsolated { model.callManager.networkChanged() } }
        if let token = VoIPPushReceiver.latestToken { model.voipTokenArrived(token) }
    }
}

/// Notices when the phone's connection changes (Wi-Fi to cellular and back, or the network coming back), so a call can
/// look for a new route at once instead of waiting for the old one to fail.
final class CallNetworkWatcher: @unchecked Sendable {
    static let shared = CallNetworkWatcher()
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "call-network")
    private var last: String?
    private var started = false

    func start(onChange: @escaping @Sendable () -> Void) {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            // What matters is which kinds of connection are usable, not the details that change all the time.
            let kinds = [NWInterface.InterfaceType.wifi, .cellular, .wiredEthernet].filter { path.usesInterfaceType($0) }.map { "\($0)" }.joined(separator: ",")
            let now = "\(path.status)-\(kinds)"
            guard let self else { return }
            let before = self.last
            self.last = now
            if before != nil, before != now, path.status == .satisfied { DispatchQueue.main.async(execute: onChange) }
        }
        monitor.start(queue: queue)
    }
}
