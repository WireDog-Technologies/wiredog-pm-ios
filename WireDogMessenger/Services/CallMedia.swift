import UIKit

enum CallMediaEvent: Equatable {
    /// The text of `failed` when the connection itself was lost (as opposed to the call's encryption failing).
    static let connectionFailed = "The connection failed"

    /// A way the other phone might reach this one: to be sent to them.
    case candidate(CallCandidate)
    case connected
    /// The connection dropped. It may come back by itself.
    case disconnected
    case failed(String)
}

/// How the call's audio and video are carried. The real one is WebRTC; tests use a stand-in.
@MainActor
protocol CallMedia: AnyObject {
    var events: AsyncStream<CallMediaEvent> { get }
    /// The caller: sets up and returns the offer to send. `key` encrypts every frame, on top of the connection's own
    /// encryption. With `relayOnly`, nothing connects except through the relay, so neither side learns the other's address.
    func makeOffer(video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) async throws -> String
    /// The person called: takes the offer, returns the answer to send.
    func accept(offer: String, video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) async throws -> String
    func apply(answer: String) async throws
    /// A new offer for a call that is running: `restartRoute` looks for new routes after the network changed, `addVideo`
    /// adds this phone's camera to an audio call.
    func makeUpdate(restartRoute: Bool, addVideo: Bool) async throws -> String
    /// The other side's new offer. Returns the answer, or nil when it is set aside because this side's own offer takes
    /// priority (`polite` is the side that gives way). `addVideo` is whether this phone agreed to send its camera too.
    func accept(update: String, polite: Bool, addVideo: Bool) async throws -> String?
    func apply(updateAnswer: String) async throws
    /// Whether this phone sends video on this connection.
    var sendsVideo: Bool { get }
    func add(candidates: [CallCandidate]) async
    func setMuted(_ muted: Bool)
    func setVideoEnabled(_ enabled: Bool)
    /// Stops and restarts the camera, for when the app goes to the background and returns.
    func setCameraPaused(_ paused: Bool)
    /// Whether the camera keeps running in a floating window when the app is left, so it need not be paused.
    var cameraSurvivesBackground: Bool { get }
    func switchCamera()
    func setSpeaker(_ on: Bool)
    /// Draws what the other side sends, or this phone's own camera, in a view.
    func showRemoteVideo(in view: UIView)
    func showLocalVideo(in view: UIView)
    func close()
}

enum CallMediaError: LocalizedError, Equatable {
    case badDescription
    case microphoneDenied
    case cameraDenied
    case unavailable

    var errorDescription: String? {
        switch self {
        case .badDescription: return "The call couldn't be set up."
        case .microphoneDenied: return "Allow the microphone in Settings to make calls."
        case .cameraDenied: return "Allow the camera in Settings to use video."
        case .unavailable: return "Calls aren't available on this device."
        }
    }
}

/// A stand-in for tests: two of them joined by a `LoopbackNetwork` "connect" once each has set up its side and heard of
/// the other's candidate, with no audio or network involved. It keeps what it was given so tests can check it.
@MainActor
final class LoopbackCallMedia: CallMedia {
    private(set) var key: Data?
    private(set) var relays: [RelayServer] = []
    private(set) var relayOnly = false
    private(set) var video = false
    private(set) var muted = false
    private(set) var videoEnabled = true
    private(set) var speaker = false
    private(set) var closed = false
    private(set) var receivedCandidates: [CallCandidate] = []
    var failToStart = false
    /// What updates this connection was asked to make and given, for tests.
    private(set) var updatesMade: [(restartRoute: Bool, addVideo: Bool)] = []
    private(set) var updatesAccepted: [(polite: Bool, addVideo: Bool)] = []
    private(set) var updateAnswers: [String] = []
    private(set) var cameraPaused = false
    private(set) var sendsVideo = false
    /// A test can make this side "win" a clash, so the other side's update is set aside.
    var ignoresUpdates = false

    let events: AsyncStream<CallMediaEvent>
    private let continuation: AsyncStream<CallMediaEvent>.Continuation
    private var haveLocal = false, haveRemote = false, connected = false
    private let name: String

    init(name: String = UUID().uuidString) {
        self.name = name
        var made: AsyncStream<CallMediaEvent>.Continuation!
        events = AsyncStream { made = $0 }
        continuation = made
    }

    private func prepare(video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) throws {
        if failToStart { throw CallMediaError.microphoneDenied }
        self.video = video; self.relays = relays; self.relayOnly = relayOnly; self.key = key
        sendsVideo = video
        haveLocal = true
        continuation.yield(.candidate(CallCandidate(sdp: "candidate:1 1 udp 2130706431 10.0.0.1 5000 typ host", mLineIndex: 0, mid: "0")))
    }

    func makeOffer(video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) async throws -> String {
        try prepare(video: video, relays: relays, relayOnly: relayOnly, key: key)
        return "v=0 offer \(name)"
    }

    func accept(offer: String, video: Bool, relays: [RelayServer], relayOnly: Bool, key: Data) async throws -> String {
        guard offer.hasPrefix("v=0") else { throw CallMediaError.badDescription }
        try prepare(video: video, relays: relays, relayOnly: relayOnly, key: key)
        haveRemote = true
        return "v=0 answer \(name)"
    }

    func apply(answer: String) async throws {
        guard answer.hasPrefix("v=0") else { throw CallMediaError.badDescription }
        haveRemote = true
        checkConnected()
    }

    func makeUpdate(restartRoute: Bool, addVideo: Bool) async throws -> String {
        updatesMade.append((restartRoute, addVideo))
        if addVideo { sendsVideo = true; video = true }
        return "v=0 update \(updatesMade.count) \(name)"
    }

    func accept(update: String, polite: Bool, addVideo: Bool) async throws -> String? {
        guard update.hasPrefix("v=0") else { throw CallMediaError.badDescription }
        updatesAccepted.append((polite, addVideo))
        if ignoresUpdates && !polite { return nil }
        if addVideo { sendsVideo = true; video = true }
        return "v=0 update answer \(name)"
    }

    func apply(updateAnswer: String) async throws {
        guard updateAnswer.hasPrefix("v=0") else { throw CallMediaError.badDescription }
        updateAnswers.append(updateAnswer)
    }

    func add(candidates: [CallCandidate]) async {
        receivedCandidates += candidates
        checkConnected()
    }

    private func checkConnected() {
        guard haveLocal, haveRemote, !receivedCandidates.isEmpty, !connected, !closed else { return }
        connected = true
        continuation.yield(.connected)
    }

    /// For tests: the connection drops, or fails.
    func simulate(_ event: CallMediaEvent) { continuation.yield(event) }

    func setMuted(_ muted: Bool) { self.muted = muted }
    func setVideoEnabled(_ enabled: Bool) { videoEnabled = enabled }
    func setCameraPaused(_ paused: Bool) { cameraPaused = paused }
    var cameraSurvivesBackground = false
    func switchCamera() {}
    func setSpeaker(_ on: Bool) { speaker = on }
    /// The views this connection was asked to draw into, for tests.
    private(set) var remoteViews: [UIView] = []
    private(set) var localViews: [UIView] = []
    func showRemoteVideo(in view: UIView) { remoteViews.append(view) }
    func showLocalVideo(in view: UIView) { localViews.append(view) }
    func close() { closed = true; continuation.finish() }
}
