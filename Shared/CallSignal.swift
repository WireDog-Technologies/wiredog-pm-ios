import Foundation

/// What two phones tell each other to set up, run and end a call. It travels inside the same sealed, encrypted
/// messages as everything else, so the server never learns who is calling whom, or anything about the call.
struct CallSignal: Codable, Equatable {
    enum Reason: String, Codable {
        /// Either side ended a call that was running.
        case hangup
        /// The person said no.
        case declined
        /// Already on another call.
        case busy
        /// The caller gave up before it was answered.
        case cancelled
        /// Nobody answered in time.
        case timeout
        /// Something went wrong on that phone.
        case failed
        /// Another of the person's own devices answered or declined, so this one stops ringing.
        case handledElsewhere
    }

    /// One call, named by the caller.
    var id: String
    /// The session description: the offer, or the answer to it.
    var sdp: String? = nil
    var video: Bool? = nil
    /// With the offer: 32 random bytes that both phones use to encrypt every audio and video frame, on top of the
    /// connection's own encryption. It travels inside the post-quantum protected message, so a recording of the call
    /// cannot be opened later even by a quantum computer.
    var key: Data? = nil
    var candidates: [CallCandidate]? = nil
    var reason: Reason? = nil
    /// A group call: which group. With the invitation, a join, a present and the end, and with each offer of the call.
    var group: String? = nil
    /// With a state notice: whether this phone's camera is sending, whether it is muted.
    var camera: Bool? = nil
    var muted: Bool? = nil
    /// With a state notice: a request to switch an audio call to video, and the answer to it.
    var ask: VideoAsk? = nil

    enum VideoAsk: String, Codable {
        case ask, accept, decline
        /// The one who asked took the request back before it was answered.
        case cancel
    }
}

/// One way the other phone might be reached, as WebRTC describes it.
struct CallCandidate: Codable, Equatable {
    var sdp: String
    var mLineIndex: Int32
    var mid: String?
}

/// Relay access for one call.
struct RelayServer: Codable, Equatable {
    var urls: [String]
    var username: String
    var credential: String
}

extension Clean {
    static let maxSDP = 16_000
    static let maxCandidates = 24
    static let maxCandidateText = 700

    /// A group's identifier as it travels in a call message: short, and only plain characters.
    static func groupIdentifier(_ id: String?) -> String? {
        guard let id, (8...80).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        return id
    }

    /// A call signal from another phone: well-formed, small, and nothing else. Whether to act on it is decided later.
    static func callSignal(_ signal: CallSignal?, kind: Payload.Kind) -> CallSignal? {
        guard var signal, UUID(uuidString: signal.id) != nil else { return nil }
        // A group, when given, has to be a plain identifier; it is only kept where it means something.
        let group = groupIdentifier(signal.group)
        if signal.group != nil, group == nil { return nil }
        signal.group = group
        func only(_ keep: Set<String>) {
            if !keep.contains("sdp") { signal.sdp = nil }
            if !keep.contains("video") { signal.video = nil }
            if !keep.contains("key") { signal.key = nil }
            if !keep.contains("candidates") { signal.candidates = nil }
            if !keep.contains("reason") { signal.reason = nil }
            if !keep.contains("group") { signal.group = nil }
            if !keep.contains("state") { signal.camera = nil; signal.muted = nil; signal.ask = nil }
        }
        switch kind {
        case .callOffer:
            guard let sdp = signal.sdp, sdp.hasPrefix("v=0"), sdp.utf8.count <= maxSDP, signal.key?.count == 32 else { return nil }
            only(["sdp", "video", "key", "group"])
        case .callAnswer:
            guard let sdp = signal.sdp, sdp.hasPrefix("v=0"), sdp.utf8.count <= maxSDP else { return nil }
            only(["sdp"])
        case .callUpdate, .callUpdateAnswer:
            guard let sdp = signal.sdp, sdp.hasPrefix("v=0"), sdp.utf8.count <= maxSDP else { return nil }
            only(["sdp"])
        case .callState:
            guard signal.camera != nil || signal.muted != nil || signal.ask != nil else { return nil }
            only(["state"])
        case .callInvite:
            guard signal.group != nil else { return nil }
            only(["video", "group"])
        case .callJoin, .callPresent:
            guard signal.group != nil else { return nil }
            only(["group"])
        case .callCandidates:
            guard let candidates = signal.candidates, !candidates.isEmpty else { return nil }
            signal.candidates = candidates.prefix(maxCandidates).filter {
                $0.sdp.hasPrefix("candidate:") && $0.sdp.utf8.count <= maxCandidateText && $0.mLineIndex >= 0 && $0.mLineIndex < 4
                    && ($0.mid?.count ?? 0) <= 16
            }
            guard !(signal.candidates ?? []).isEmpty else { return nil }
            only(["candidates"])
        case .callEnd:
            guard signal.reason != nil else { return nil }
            only(["reason", "group"])
        default:
            return nil
        }
        return signal
    }
}
