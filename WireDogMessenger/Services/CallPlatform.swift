import AVFoundation
import CallKit
import LiveKitWebRTC
import PushKit
import UIKit

/// Apple's call screen, ringing and audio handling (CallKit). Calls are kept out of the Phone app's recents, so no list of
/// who a person called lives anywhere but this app.
@MainActor
final class CallKitPlatform: NSObject, CallPlatform, CXProviderDelegate {
    var onAnswer: ((UUID) -> Void)?
    var onEnd: ((UUID) -> Void)?
    var onMute: ((UUID, Bool) -> Void)?

    private let provider: CXProvider
    private let controller = CXCallController()

    override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
        // CallKit decides when the audio may start; WebRTC waits for it.
        let audio = LKRTCAudioSession.sharedInstance()
        audio.useManualAudio = true
        audio.isAudioEnabled = false
    }

    private func update(_ name: String, video: Bool) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: name)
        update.localizedCallerName = name
        update.hasVideo = video
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }

    func reportIncoming(callID: UUID, name: String, video: Bool) {
        provider.reportNewIncomingCall(with: callID, update: update(name, video: video)) { error in
            if let error { AppLog.error("call", "The system refused the incoming call: \((error as NSError).code)") }
        }
    }

    func updateIncoming(callID: UUID, name: String, video: Bool) {
        provider.reportCall(with: callID, updated: update(name, video: video))
    }

    func reportOutgoing(callID: UUID, name: String, video: Bool) {
        let action = CXStartCallAction(call: callID, handle: CXHandle(type: .generic, value: name))
        action.isVideo = video
        controller.request(CXTransaction(action: action)) { error in
            if let error { AppLog.error("call", "The system refused the outgoing call: \((error as NSError).code)") }
        }
    }

    private var audioActive = false
    private var audioWaiters: [CheckedContinuation<Void, Never>] = []

    func audioReady(callID: UUID) async {
        if audioActive { return }
        // The iPad app on a Mac has no call system that switches the audio on (it never says so), so it is switched on here
        // straight away, with no wait.
        if ProcessInfo.processInfo.isiOSAppOnMac { switchAudioOnHere(); return }
        await withCheckedContinuation { continuation in
            audioWaiters.append(continuation)
            // Never wait for ever: if the system doesn't switch it on, switch it on here (a call with the audio left off
            // sends and plays nothing) and carry on.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                if !self.audioActive {
                    AppLog.error("call", "The system did not switch the call audio on, so it is switched on here")
                    self.switchAudioOnHere()
                }
                self.releaseAudioWaiters()
            }
        }
    }

    /// Whether this app, not the system, switched the audio on (so it must switch it off).
    private var audioOnByUs = false

    /// What the system does when it switches a call's audio on: the audio session is made active and the call engine is
    /// told it may use it.
    private func switchAudioOnHere() {
        guard !audioActive else { return }
        prepareAudio(video: false)
        let session = AVAudioSession.sharedInstance()
        do { try session.setActive(true) } catch { AppLog.error("call", "The call audio couldn't be switched on: \((error as NSError).code)") }
        let audio = LKRTCAudioSession.sharedInstance()
        audio.audioSessionDidActivate(session)
        audio.isAudioEnabled = true
        audioActive = true
        audioOnByUs = true
        AppLog.info("call", "The call audio is on (switched on here)")
        releaseAudioWaiters()
    }

    private func switchAudioOffHere() {
        guard audioOnByUs else { return }
        audioOnByUs = false
        let session = AVAudioSession.sharedInstance()
        let audio = LKRTCAudioSession.sharedInstance()
        audio.isAudioEnabled = false
        audio.audioSessionDidDeactivate(session)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        audioActive = false
    }

    private func releaseAudioWaiters() {
        let waiting = audioWaiters
        audioWaiters = []
        for continuation in waiting { continuation.resume() }
    }

    func requestAnswer(callID: UUID) {
        controller.request(CXTransaction(action: CXAnswerCallAction(call: callID))) { [weak self] error in
            guard let error else { return }
            // The system doesn't know this call: carry on without its help (the audio may stay off).
            AppLog.error("call", "The system refused to answer: \((error as NSError).code)")
            Task { @MainActor in self?.onAnswer?(callID) }
        }
    }

    func requestEnd(callID: UUID) {
        controller.request(CXTransaction(action: CXEndCallAction(call: callID))) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in self?.onEnd?(callID) }
        }
    }

    func reportConnected(callID: UUID) { provider.reportOutgoingCall(with: callID, connectedAt: Date()) }

    func reportEnded(callID: UUID) {
        provider.reportCall(with: callID, endedAt: Date(), reason: .remoteEnded)
        switchAudioOffHere()
    }

    private func prepareAudio(video: Bool) {
        let session = LKRTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        try? session.setCategory(AVAudioSession.Category.playAndRecord, with: [.allowBluetooth])
        // Always voice chat, even for video. Video chat mode sends the sound to the loudspeaker and ignores "speaker off",
        // so one phone could not be taken off the speaker. (A video call starts on the speaker by an explicit choice.)
        try? session.setMode(.voiceChat)
        session.unlockForConfiguration()
    }

    // MARK: CXProviderDelegate

    nonisolated func providerDidReset(_ provider: CXProvider) {}

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor in
            self.prepareAudio(video: action.isVideo)
            provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor in
            self.prepareAudio(video: false)
            AppLog.info("call", "Answered through the system")
            self.onAnswer?(action.callUUID)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor in
            self.switchAudioOffHere()
            self.onEnd?(action.callUUID)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor in
            self.onMute?(action.callUUID, action.isMuted)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        Task { @MainActor in
            let audio = LKRTCAudioSession.sharedInstance()
            audio.audioSessionDidActivate(audioSession)
            audio.isAudioEnabled = true
            self.audioActive = true
            self.releaseAudioWaiters()
            AppLog.info("call", "The system switched the call audio on")
        }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        Task { @MainActor in
            let audio = LKRTCAudioSession.sharedInstance()
            audio.audioSessionDidDeactivate(audioSession)
            audio.isAudioEnabled = false
            self.audioActive = false
        }
    }
}

/// Receives Apple's ring for a call (a VoIP push), even when the app is closed. Every ring must be reported to CallKit
/// before it is finished, or iOS stops delivering them, so the handler reports a call straight away.
final class VoIPPushReceiver: NSObject, PKPushRegistryDelegate {
    nonisolated(unsafe) static let shared = VoIPPushReceiver()
    nonisolated(unsafe) static var latestToken: Data?
    nonisolated(unsafe) var onToken: ((Data) -> Void)?
    /// Reports a call, and finishes when it has.
    nonisolated(unsafe) var onRing: ((@escaping () -> Void) -> Void)?
    private var registry: PKPushRegistry?

    /// Called once, as the app launches (including when a ring launches it in the background).
    func start() {
        guard registry == nil else { return }
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        self.registry = registry
    }

    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        // The token is never logged.
        AppLog.info("call", "Apple gave this phone a ringing token")
        Self.latestToken = pushCredentials.token
        onToken?(pushCredentials.token)
    }

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
                      completion: @escaping () -> Void) {
        if let onRing { onRing(completion) } else { completion() }
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        Self.latestToken = nil
    }
}
