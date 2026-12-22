import AVFoundation
import LiveKitWebRTC
import UIKit

/// The real call media: WebRTC, with every audio and video frame also encrypted with a key that only the two phones
/// hold (frame encryption, AES-GCM). The key comes from the call's offer, which travels inside the post-quantum
/// protected message, so a recording of the call cannot be opened later even by a quantum computer. Media is never
/// sent unless the frame encryption is attached to it first, and a frame that can't be decrypted is discarded.
@MainActor
final class WebRTCCallMedia: NSObject, CallMedia {
    static let factory: LKRTCPeerConnectionFactory = {
        LKRTCInitializeSSL()
        return LKRTCPeerConnectionFactory(encoderFactory: LKRTCDefaultVideoEncoderFactory(), decoderFactory: LKRTCDefaultVideoDecoderFactory())
    }()

    let events: AsyncStream<CallMediaEvent>
    private let continuation: AsyncStream<CallMediaEvent>.Continuation

    private var connection: LKRTCPeerConnection?
    private var keyProvider: LKRTCFrameCryptorKeyProvider?
    private var cryptors: [LKRTCFrameCryptor] = []
    private var audioTrack: LKRTCAudioTrack?
    private var videoTrack: LKRTCVideoTrack?
    private var holdsCamera = false
    /// This phone's own preview views that asked before the camera was on this connection (an audio call that becomes video).
    private var waitingLocalViews: [LKRTCVideoRenderer] = []
    private var remoteVideoTrack: LKRTCVideoTrack? {
        didSet { if let remoteVideoTrack { for renderer in remoteRenderers { remoteVideoTrack.add(renderer) } } }
    }
    private var remoteRenderers: [LKRTCVideoRenderer] = []
    private var pendingCandidates: [LKRTCIceCandidate] = []
    private var haveRemote = false
    private var closed = false
    /// Tests turn this off so no microphone or camera is needed.
    private let capture: Bool

    init(capture: Bool = true) {
        self.capture = capture
        var made: AsyncStream<CallMediaEvent>.Continuation!
        events = AsyncStream { made = $0 }
        continuation = made
        super.init()
    }

    // MARK: Set up

    private func build(video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) throws -> LKRTCPeerConnection {
        guard key.count == 32 else { throw CallMediaError.badDescription }
        let configuration = LKRTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.iceServers = relays.map { LKRTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential) }
        // Through the relay only: neither phone is told the other's address.
        configuration.iceTransportPolicy = relayOnly ? .relay : .all
        configuration.continualGatheringPolicy = .gatherContinually
        let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: ["DtlsSrtpKeyAgreement": "true"])
        guard let connection = Self.factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else { throw CallMediaError.unavailable }
        self.connection = connection

        // The key goes in first, so nothing can be sent before it is there.
        // Unlimited tolerance for a frame or two that arrive before the other side's key is ready (the usual setting); frames
        // are still never played unless they decrypt, and none are sent unencrypted.
        let provider = LKRTCFrameCryptorKeyProvider(ratchetSalt: Data("wpm-call-v1".utf8), ratchetWindowSize: 0, sharedKeyMode: true,
                                                    uncryptedMagicBytes: nil, failureTolerance: -1, keyRingSize: 16, discardFrameWhenCryptorNotReady: true)
        provider.setSharedKey(key, with: 0)
        keyProvider = provider

        let session = AVAudioSession.sharedInstance()
        AppLog.info("call", "Audio session: \(session.category.rawValue), \(session.mode.rawValue), input available \(session.isInputAvailable), other audio \(session.isOtherAudioPlaying)")
        let audioSource = Self.factory.audioSource(with: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        let audio = Self.factory.audioTrack(with: audioSource, trackId: "audio0")
        audio.isEnabled = capture
        audioTrack = audio
        if let sender = connection.add(audio, streamIds: ["call"]) { encrypt(sender: sender, label: "audio") }

        if video { addVideoTrack(to: connection) }
        return connection
    }

    /// This phone's camera, on this connection. The camera itself is shared by every connection of the call.
    @discardableResult
    private func addVideoTrack(to connection: LKRTCPeerConnection) -> LKRTCRtpSender? {
        guard videoTrack == nil else { return nil }
        let track = CallCamera.shared.acquire(capture: capture)
        holdsCamera = true
        videoTrack = track
        flushLocalViews()
        guard let sender = connection.add(track, streamIds: ["call"]) else { return nil }
        encrypt(sender: sender, label: "video")
        return sender
    }

    var sendsVideo: Bool { videoTrack != nil }

    private func encrypt(sender: LKRTCRtpSender, label: String) {
        guard let provider = keyProvider,
              let cryptor = LKRTCFrameCryptor(factory: Self.factory, rtpSender: sender, participantId: "local-\(label)", algorithm: .aesGcm, keyProvider: provider) else {
            continuation.yield(.failed("Couldn't encrypt the call"))
            return
        }
        cryptor.delegate = self
        cryptor.keyIndex = 0
        cryptor.enabled = true
        cryptors.append(cryptor)
    }

    private var decrypting: Set<String> = []

    private func decrypt(receiver: LKRTCRtpReceiver, label: String) {
        // Attached once per receiver, however many callbacks mention it.
        guard decrypting.insert(receiver.receiverId).inserted else { return }
        guard let provider = keyProvider,
              let cryptor = LKRTCFrameCryptor(factory: Self.factory, rtpReceiver: receiver, participantId: "remote-\(label)", algorithm: .aesGcm, keyProvider: provider) else {
            continuation.yield(.failed("Couldn't decrypt the call"))
            return
        }
        cryptor.delegate = self
        cryptor.keyIndex = 0
        cryptor.enabled = true
        cryptors.append(cryptor)
    }

    // MARK: Negotiating

    func makeOffer(video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) async throws -> String {
        let connection = try build(video: video, relays: relays, relayOnly: relayOnly, key: key)
        let constraints = LKRTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveAudio": "true", "OfferToReceiveVideo": video ? "true" : "false"], optionalConstraints: nil)
        let offer = try await connection.offer(for: constraints)
        try await connection.setLocalDescription(offer)
        return offer.sdp
    }

    func accept(offer: String, video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) async throws -> String {
        guard offer.hasPrefix("v=0") else { throw CallMediaError.badDescription }
        let connection = try build(video: video, relays: relays, relayOnly: relayOnly, key: key)
        try await connection.setRemoteDescription(LKRTCSessionDescription(type: .offer, sdp: offer))
        haveRemote = true
        await flushCandidates()
        let answer = try await connection.answer(for: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        try await connection.setLocalDescription(answer)
        return answer.sdp
    }

    func apply(answer: String) async throws {
        guard answer.hasPrefix("v=0"), let connection else { throw CallMediaError.badDescription }
        try await connection.setRemoteDescription(LKRTCSessionDescription(type: .answer, sdp: answer))
        haveRemote = true
        await flushCandidates()
    }

    // MARK: Changing a call that is running

    func makeUpdate(restartRoute: Bool, addVideo: Bool) async throws -> String {
        guard let connection else { throw CallMediaError.unavailable }
        if addVideo { addVideoTrack(to: connection) }
        if restartRoute { connection.restartIce() }
        let offer = try await connection.offer(for: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        try await connection.setLocalDescription(offer)
        return offer.sdp
    }

    func accept(update: String, polite: Bool, addVideo: Bool) async throws -> String? {
        guard update.hasPrefix("v=0"), let connection else { throw CallMediaError.badDescription }
        // Both sides changed the call at once: one gives way. The side whose own offer stands ignores the other's.
        if connection.signalingState == .haveLocalOffer {
            guard polite else { return nil }
            try await connection.setLocalDescription(LKRTCSessionDescription(type: .rollback, sdp: ""))
        }
        try await connection.setRemoteDescription(LKRTCSessionDescription(type: .offer, sdp: update))
        haveRemote = true
        if addVideo, videoTrack == nil {
            // The other side added video and this phone agreed: send the camera back on the same video line.
            let track = CallCamera.shared.acquire(capture: capture)
            holdsCamera = true
            videoTrack = track
            flushLocalViews()
            if let transceiver = connection.transceivers.first(where: { $0.mediaType == .video }) {
                transceiver.sender.track = track
                var error: NSError?
                transceiver.setDirection(.sendRecv, error: &error)
                encrypt(sender: transceiver.sender, label: "video")
            }
        }
        await flushCandidates()
        let answer = try await connection.answer(for: LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        try await connection.setLocalDescription(answer)
        return answer.sdp
    }

    func apply(updateAnswer: String) async throws {
        guard updateAnswer.hasPrefix("v=0"), let connection else { throw CallMediaError.badDescription }
        // An answer to an offer that was set aside in a clash is not for us any more.
        guard connection.signalingState == .haveLocalOffer else { return }
        try await connection.setRemoteDescription(LKRTCSessionDescription(type: .answer, sdp: updateAnswer))
        await flushCandidates()
    }

    func add(candidates: [CallCandidate]) async {
        AppLog.info("call", "The other phone sent \(candidates.count) route(s): \(candidates.map { Self.kind(of: $0.sdp) }.joined(separator: ", "))")
        for candidate in candidates {
            pendingCandidates.append(LKRTCIceCandidate(sdp: candidate.sdp, sdpMLineIndex: candidate.mLineIndex, sdpMid: candidate.mid))
        }
        if haveRemote { await flushCandidates() }
    }

    private func flushCandidates() async {
        guard let connection else { return }
        let waiting = pendingCandidates
        pendingCandidates = []
        for candidate in waiting { try? await connection.add(candidate) }
    }

    // MARK: Controls

    func setMuted(_ muted: Bool) { audioTrack?.isEnabled = !muted }

    func setVideoEnabled(_ enabled: Bool) { videoTrack?.isEnabled = enabled }

    func setCameraPaused(_ paused: Bool) { if holdsCamera { CallCamera.shared.setPaused(paused) } }

    var cameraSurvivesBackground: Bool { holdsCamera && CallCamera.shared.survivesBackground }

    func switchCamera() { if holdsCamera { CallCamera.shared.flip() } }

    func setSpeaker(_ on: Bool) {
        let session = LKRTCAudioSession.sharedInstance()
        session.lockForConfiguration()
        try? session.overrideOutputAudioPort(on ? .speaker : .none)
        session.unlockForConfiguration()
    }

    func showRemoteVideo(in view: UIView) {
        guard let renderer = view as? LKRTCVideoRenderer else { return }
        remoteRenderers.append(renderer)
        remoteVideoTrack?.add(renderer)
    }

    func showLocalVideo(in view: UIView) {
        guard let renderer = view as? LKRTCVideoRenderer else { return }
        if holdsCamera { CallCamera.shared.show(in: renderer) } else { waitingLocalViews.append(renderer) }
    }

    private func flushLocalViews() {
        for renderer in waitingLocalViews { CallCamera.shared.show(in: renderer) }
        waitingLocalViews = []
    }

    // MARK: Diagnostics

    private var statsTask: Task<Void, Never>?

    /// Every few seconds while the call is up, a line saying how much audio went out and came in, and how loud. Numbers
    /// only: nothing about what was said.
    private func startStatsLog() {
        guard statsTask == nil else { return }
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, let connection = self.connection else { return }
                connection.statistics { report in
                    var sent = 0.0, received = 0.0, lost = 0.0, remoteLevel = -1.0, micLevel = -1.0
                    var videoSent = 0.0, videoReceived = 0.0, framesSent = 0.0, framesDecoded = 0.0, framesCaptured = -1.0
                    for stat in report.statistics.values {
                        let values = stat.values
                        let kind = (values["kind"] as? String) ?? (values["mediaType"] as? String) ?? ""
                        if kind == "video" {
                            switch stat.type {
                            case "outbound-rtp":
                                videoSent += (values["bytesSent"] as? NSNumber)?.doubleValue ?? 0
                                framesSent += (values["framesSent"] as? NSNumber)?.doubleValue ?? 0
                            case "inbound-rtp":
                                videoReceived += (values["bytesReceived"] as? NSNumber)?.doubleValue ?? 0
                                framesDecoded += (values["framesDecoded"] as? NSNumber)?.doubleValue ?? 0
                            case "media-source": framesCaptured = (values["frames"] as? NSNumber)?.doubleValue ?? framesCaptured
                            default: break
                            }
                            continue
                        }
                        guard kind == "audio" else { continue }
                        switch stat.type {
                        case "outbound-rtp": sent += (values["bytesSent"] as? NSNumber)?.doubleValue ?? 0
                        case "inbound-rtp":
                            received += (values["bytesReceived"] as? NSNumber)?.doubleValue ?? 0
                            lost += (values["packetsLost"] as? NSNumber)?.doubleValue ?? 0
                            remoteLevel = (values["audioLevel"] as? NSNumber)?.doubleValue ?? remoteLevel
                        case "media-source": micLevel = (values["audioLevel"] as? NSNumber)?.doubleValue ?? micLevel
                        default: break
                        }
                    }
                    if videoSent + videoReceived + framesCaptured > 0 {
                        AppLog.info("call", "Video: sent \(Int(videoSent)) B (\(Int(framesSent)) frames), received \(Int(videoReceived)) B (\(Int(framesDecoded)) decoded), camera frames \(Int(framesCaptured))")
                    }
                    AppLog.info("call", "Audio: sent \(Int(sent)) B, received \(Int(received)) B, lost \(Int(lost)), mic level \(String(format: "%.3f", micLevel)), remote level \(String(format: "%.3f", remoteLevel))")
                }
            }
        }
    }

    /// Only the kind of a route (host, srflx, relay), never its address.
    nonisolated private static func kind(of sdp: String) -> String {
        let parts = sdp.split(separator: " ")
        if let at = parts.firstIndex(of: "typ"), at + 1 < parts.count { return String(parts[at + 1]) }
        return "unknown"
    }

    nonisolated private static func name(of state: LKRTCFrameCryptorState) -> String {
        switch state {
        case .new: return "new"
        case .ok: return "ok"
        case .encryptionFailed: return "encryption failed"
        case .decryptionFailed: return "decryption failed"
        case .missingKey: return "missing key"
        case .keyRatcheted: return "key ratcheted"
        case .internalError: return "internal error"
        @unknown default: return "unknown"
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        statsTask?.cancel()
        if holdsCamera { CallCamera.shared.release(); holdsCamera = false }
        for cryptor in cryptors { cryptor.enabled = false }
        cryptors = []
        connection?.close()
        connection = nil
        continuation.finish()
    }
}

extension WebRTCCallMedia: LKRTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange stateChanged: LKRTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd stream: LKRTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove stream: LKRTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: LKRTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceGatheringState) {
        AppLog.info("call", "Finding a route: gathering \(newState == .complete ? "complete" : newState == .gathering ? "started" : "new")")
    }

    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didFailToGatherIceCandidate event: LKRTCIceCandidateErrorEvent) {
        // The relay's own answer (for example 401 means it refused the credentials). No addresses are logged.
        AppLog.error("call", "Route problem \(event.errorCode): \(event.errorText) (\(event.url.split(separator: "?").first.map(String.init) ?? ""))")
    }
    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didRemove candidates: [LKRTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didOpen dataChannel: LKRTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didGenerate candidate: LKRTCIceCandidate) {
        let found = CallCandidate(sdp: candidate.sdp, mLineIndex: candidate.sdpMLineIndex, mid: candidate.sdpMid)
        AppLog.info("call", "Found a route of kind \(Self.kind(of: candidate.sdp))")
        Task { @MainActor in self.continuation.yield(.candidate(found)) }
    }

    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didAdd rtpReceiver: LKRTCRtpReceiver, streams mediaStreams: [LKRTCMediaStream]) {
        Task { @MainActor in
            self.decrypt(receiver: rtpReceiver, label: rtpReceiver.track?.kind ?? "media")
            if let video = rtpReceiver.track as? LKRTCVideoTrack { self.remoteVideoTrack = video }
        }
    }

    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didStartReceivingOn transceiver: LKRTCRtpTransceiver) {
        let receiver = transceiver.receiver
        Task { @MainActor in
            // What arrives is decrypted with the shared key before anything plays it.
            self.decrypt(receiver: receiver, label: receiver.track?.kind ?? "media")
            if let video = receiver.track as? LKRTCVideoTrack { self.remoteVideoTrack = video }
        }
    }

    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCPeerConnectionState) {
        Task { @MainActor in
            switch newState {
            case .connected:
                self.continuation.yield(.connected)
                self.startStatsLog()
            case .disconnected: self.continuation.yield(.disconnected)
            case .failed: self.continuation.yield(.failed(CallMediaEvent.connectionFailed))
            default: break
            }
        }
    }

    nonisolated func peerConnection(_ peerConnection: LKRTCPeerConnection, didChange newState: LKRTCIceConnectionState) {
        let names: [LKRTCIceConnectionState: String] = [.new: "new", .checking: "checking", .connected: "connected", .completed: "completed",
                                                         .failed: "failed", .disconnected: "disconnected", .closed: "closed", .count: "count"]
        AppLog.info("call", "Route check: \(names[newState] ?? "unknown")")
    }
}

extension WebRTCCallMedia: LKRTCFrameCryptorDelegate {
    nonisolated func frameCryptor(_ frameCryptor: LKRTCFrameCryptor, didStateChangeWithParticipantId participantId: String, with state: LKRTCFrameCryptorState) {
        AppLog.info("call", "Frame encryption \(participantId): \(Self.name(of: state))")
        // A frame that can't be encrypted or decrypted is dropped by the library; if it keeps happening, the call ends.
        if state == .encryptionFailed || state == .decryptionFailed || state == .internalError {
            Task { @MainActor in self.continuation.yield(.failed("The call's encryption failed")) }
        }
    }
}
