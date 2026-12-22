import AVFoundation
import Observation
import UIKit

/// The phone's own call screen and ringing (CallKit), behind a protocol so tests don't need them.
@MainActor
protocol CallPlatform: AnyObject {
    /// A call is coming in. `name` is what the lock screen may show.
    func reportIncoming(callID: UUID, name: String, video: Bool)
    /// A call already reported (when a ring came before its message) now has its name and kind.
    func updateIncoming(callID: UUID, name: String, video: Bool)
    func reportOutgoing(callID: UUID, name: String, video: Bool)
    func reportConnected(callID: UUID)
    func reportEnded(callID: UUID)
    /// The person tapped Accept or End on OUR screen. It goes through the system so it knows, because the system is
    /// what switches the audio on and off; the system then calls `onAnswer` or `onEnd`, which do the real work.
    func requestAnswer(callID: UUID)
    func requestEnd(callID: UUID)
    /// Waits until the system has switched the call audio on (or a few seconds have passed). The audio engine has to be
    /// built after that, or it never starts capturing the microphone.
    func audioReady(callID: UUID) async
    /// The person acted on the system's call screen, or the system carried out a request above.
    var onAnswer: ((UUID) -> Void)? { get set }
    var onEnd: ((UUID) -> Void)? { get set }
    var onMute: ((UUID, Bool) -> Void)? { get set }
}

@MainActor
final class NoCallPlatform: CallPlatform {
    nonisolated init() {}
    /// Tests can hold the system's reply back, to check that nothing happens until it comes.
    var confirmsAtOnce = true
    private(set) var requestedAnswers: [UUID] = [], requestedEnds: [UUID] = []
    /// Tests can hold the audio back, to check that the media is not built before it is on.
    var holdsAudio = false
    private var gate: CheckedContinuation<Void, Never>?
    func audioReady(callID: UUID) async {
        guard holdsAudio else { return }
        await withCheckedContinuation { gate = $0 }
    }
    func releaseAudio() { holdsAudio = false; gate?.resume(); gate = nil }
    func requestAnswer(callID: UUID) { requestedAnswers.append(callID); if confirmsAtOnce { onAnswer?(callID) } }
    func requestEnd(callID: UUID) { requestedEnds.append(callID); if confirmsAtOnce { onEnd?(callID) } }
    var onAnswer: ((UUID) -> Void)?
    var onEnd: ((UUID) -> Void)?
    var onMute: ((UUID, Bool) -> Void)?
    private(set) var incoming: [UUID] = [], outgoing: [UUID] = [], connected: [UUID] = [], ended: [UUID] = []
    func reportIncoming(callID: UUID, name: String, video: Bool) { incoming.append(callID) }
    private(set) var updated: [UUID] = []
    func updateIncoming(callID: UUID, name: String, video: Bool) { updated.append(callID) }
    func reportOutgoing(callID: UUID, name: String, video: Bool) { outgoing.append(callID) }
    func reportConnected(callID: UUID) { connected.append(callID) }
    func reportEnded(callID: UUID) { ended.append(callID) }
}

/// Who a call may come from or go to: a person we have a chat with and have not blocked.
struct CallPeer: Equatable {
    var name: String
    var tone: AvatarTone
    /// What may show on the lock screen: their name, or just "WireDog" when the person hides names in alerts.
    var lockScreenName: String
    /// The chat with this person is muted.
    var muted = false
}

/// A group as a call needs to know it: who is in it, and how to write to each of them.
struct GroupCallInfo {
    var name: String
    var tone: AvatarTone
    var lockScreenName: String
    /// The group chat is muted.
    var muted = false
    /// Everyone but this person, not blocked.
    var members: [GroupCallMember]
}

struct GroupCallMember: Equatable {
    var accountID: String
    var name: String
    var tone: AvatarTone
    /// What the group gave us to write to them sealed, when no chat of our own has it.
    var deliveryKey: Data?
}

enum CallStartError: LocalizedError, Equatable {
    case notAllowed
    case alreadyInCall
    case offline
    /// No relay is set up and the person has not allowed direct calls.
    case needsRelay
    case media(CallMediaError)
    case sending
    /// A group call can hold this many people; more would need a server in the middle.
    case groupFull
    case notInGroup

    var errorDescription: String? {
        switch self {
        case .notAllowed: return "You can only call people you have chatted with."
        case .alreadyInCall: return "You're already on a call."
        case .offline: return "Connect to the internet to make a call."
        case .needsRelay: return "Calls go through WireDog's relay servers, so neither person sees the other's internet address, and they can't be reached right now. Try again in a little while, or turn off Use WireDog relay for calls in Settings, Privacy."
        case .media(let error): return error.errorDescription
        case .sending: return "The call couldn't be started. Try again."
        case .groupFull: return "This call is full."
        case .notInGroup: return "You can only call a group you are in."
        }
    }
}

/// Sets up, runs and ends calls. The phones tell each other what they need through the same sealed messages as
/// everything else (an offer, an answer, how each can be reached, the end), so the server never learns who is calling
/// whom. The audio and video go through WebRTC, relayed, with every frame encrypted again with a
/// key that travels inside the offer. One call at a time.
///
/// A call is made of "legs": one connection to each other person, each with its own key. A one-to-one call has one leg;
/// a group call has one to each of the others (a mesh, so it is limited to `Limits.maxGroup` people).
@MainActor
@Observable
final class CallManager {
    /// What the call screen shows. Nil when there is no call.
    private(set) var session: CallSession?

    @ObservationIgnored private let messenger: () -> Messenger
    @ObservationIgnored var platform: CallPlatform {
        didSet { wire() }
    }
    @ObservationIgnored var makeMedia: () -> CallMedia
    /// Whether the microphone (and camera, for video) may be used. Asked when a call starts or is answered.
    @ObservationIgnored var permissions: (Bool) async -> Bool = { _ in true }
    /// Whether a call from a muted chat rings. Settings, Notifications, While muted.
    @ObservationIgnored var ringsWhenMuted = true
    @ObservationIgnored private let peer: (String) -> CallPeer?
    @ObservationIgnored private let group: (String) -> GroupCallInfo?
    @ObservationIgnored private let directAllowed: () -> Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let record: (CallRecord) -> Void
    @ObservationIgnored private let limits: Limits

    struct Limits {
        /// How long a call rings for the caller, and for the person called.
        var ring: TimeInterval = 45
        /// How long a dropped connection is given to come back, counted from when the network is back.
        var reconnect: TimeInterval = 25
        /// How long a new connection is given to come up.
        var connect: TimeInterval = 30
        /// How soon after a connection drops a new route is tried, and how often after that.
        var retryFirst: TimeInterval = 3
        var retryEvery: TimeInterval = 10
        /// An offer older than this is not rung: the call is over.
        var staleOffer: TimeInterval = 60
        /// Candidates are sent together, after this long.
        var candidateBatch: TimeInterval = 0.15
        /// How many people a group call holds.
        var maxGroup = 4
        /// How long someone joining a group call waits to hear from anyone before deciding it has ended.
        var joinWait: TimeInterval = 10
    }

    /// One connection to one other person.
    private final class Leg {
        let peerID: String
        let peer: CallPeer
        let deliveryKey: Data?
        /// Whether this phone sent the first offer. The other side is the one that gives way when both change the call at once.
        let makesOffer: Bool
        var key: Data
        var media: CallMedia?
        var offer: String?
        var offerAt: Date?
        var remoteCandidates: [CallCandidate] = []
        var outbox: [CallCandidate] = []
        /// The offer and answer have both been exchanged.
        var answered = false
        /// Has connected at least once.
        var connected = false
        /// Connected right now (false while dropped).
        var connectedNow = false
        var closed = false
        /// This phone agreed to send its camera when the other side adds video.
        var agreedVideo = false
        var remoteCameraOff = false
        var remoteMuted = false
        var retry: Task<Void, Never>?
        var giveUp: Task<Void, Never>?
        var tasks: [Task<Void, Never>] = []

        init(peerID: String, peer: CallPeer, deliveryKey: Data?, makesOffer: Bool, key: Data) {
            self.peerID = peerID; self.peer = peer; self.deliveryKey = deliveryKey; self.makesOffer = makesOffer; self.key = key
        }
    }

    private final class Active {
        /// What the system's call screen knows it by.
        let uuid: UUID
        /// What the phones know it by: the caller's ID.
        let callID: String
        let groupID: String?
        let name: String
        let tone: AvatarTone
        var video: Bool
        /// This phone started the call.
        let startedHere: Bool
        /// The person accepted (or started) it.
        var joined: Bool
        var legs: [String: Leg] = [:]
        /// A group's members, by account: who may take part.
        var members: [String: GroupCallMember] = [:]
        /// A group call this phone started: the people invited who have not joined, or said no.
        var pending: Set<String> = []
        var connectedOnce = false
        var ended = false
        var cameraOff = false
        var muted = false
        var inBackground = false
        /// The camera is paused (the app is in the background and the camera can't run there).
        var cameraPaused = false
        /// Camera and mute notices waiting to go: only the latest of each is sent, and not more often than every 0.4 s.
        var stateTask: Task<Void, Never>?
        var pendingCamera: Bool?
        var pendingMuted: Bool?
        /// What the other side was last told about this camera. Nil until it has been told anything (it assumes on).
        var lastSentCamera: Bool?
        var tasks: [Task<Void, Never>] = []

        var isGroup: Bool { groupID != nil }

        init(uuid: UUID, callID: String, groupID: String?, name: String, tone: AvatarTone, video: Bool, startedHere: Bool, joined: Bool) {
            self.uuid = uuid; self.callID = callID; self.groupID = groupID; self.name = name; self.tone = tone
            self.video = video; self.startedHere = startedHere; self.joined = joined
        }
    }

    @ObservationIgnored private var active: Active?

    /// A group call that was rung and not answered, which can still be joined for a while: someone may still be on it.
    struct Joinable: Equatable {
        var callID: String
        var video: Bool
        var since: Date
    }
    private(set) var joinable: [String: Joinable] = [:]
    /// How long after a ring a group call still offers "Join".
    private static let joinWindow: TimeInterval = 30 * 60

    func joinableCall(in groupID: String) -> Joinable? {
        guard let call = joinable[groupID], now().timeIntervalSince(call.since) < Self.joinWindow, active == nil else { return nil }
        return call
    }

    init(messenger: @escaping () -> Messenger, platform: CallPlatform = NoCallPlatform(), makeMedia: @escaping () -> CallMedia,
         peer: @escaping (String) -> CallPeer?, group: @escaping (String) -> GroupCallInfo? = { _ in nil },
         directAllowed: @escaping () -> Bool = { false }, now: @escaping () -> Date = Date.init,
         limits: Limits = Limits(), record: @escaping (CallRecord) -> Void = { _ in }) {
        self.messenger = messenger
        self.platform = platform
        self.makeMedia = makeMedia
        self.peer = peer
        self.group = group
        self.directAllowed = directAllowed
        self.now = now
        self.limits = limits
        self.record = record
        wire()
    }

    private func wire() {
        platform.onAnswer = { [weak self] id in self.map { manager in Task { @MainActor in await manager.answer(id) } } }
        platform.onEnd = { [weak self] id in self?.systemEnded(id) }
        platform.onMute = { [weak self] id, muted in self?.setMuted(muted, systemID: id) }
    }

    var isBusy: Bool { active != nil }
    /// For tests: the media of the call in progress (the first leg's).
    var currentMedia: CallMedia? { active?.legs.values.sorted { $0.peerID < $1.peerID }.first?.media }
    /// For tests: the media of every leg, by who it is with.
    var legMedia: [String: CallMedia] { (active?.legs ?? [:]).compactMapValues(\.media) }

    /// For the screen gallery and previews: shows a call without making one.
    func preview(_ sample: CallSession?) { session = sample }

    private var myID: String { messenger().me?.accountID ?? "" }

    // MARK: Starting a call

    func start(to accountID: String, video: Bool) async throws {
        guard let who = peer(accountID) else { throw CallStartError.notAllowed }
        guard active == nil else { throw CallStartError.alreadyInCall }
        guard messenger().isLive else { throw CallStartError.offline }
        let relays = await messenger().relayServers() ?? []
        guard !relays.isEmpty || directAllowed() else { throw CallStartError.needsRelay }
        guard await permissions(video) else { throw CallStartError.media(.microphoneDenied) }
        guard active == nil else { throw CallStartError.alreadyInCall }

        let key = try Self.newKey()
        let uuid = UUID()
        let call = Active(uuid: uuid, callID: uuid.uuidString.lowercased(), groupID: nil, name: who.name, tone: who.tone, video: video, startedHere: true, joined: true)
        let leg = Leg(peerID: accountID, peer: who, deliveryKey: nil, makesOffer: true, key: key)
        call.legs[accountID] = leg
        active = call; syncInbox()
        session = CallSession(id: call.uuid, name: who.name, tone: who.tone, isVideo: video, phase: .calling)
        refreshParticipants()
        do {
            // The system's call screen first, and the audio it switches on: the media is built only after that.
            platform.reportOutgoing(callID: call.uuid, name: who.lockScreenName, video: video)
            await platform.audioReady(callID: call.uuid)
            guard !call.ended else { return }
            try await offer(to: leg, in: call, video: video, relays: relays)
        } catch {
            finish(call, tell: false, recordAs: .outgoing, report: true)
            if let error = error as? CallMediaError { throw CallStartError.media(error) }
            if let error = error as? CallStartError { throw error }
            throw CallStartError.sending
        }
        guard !call.ended else { return }
        call.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.ring ?? 45))
            guard !Task.isCancelled, let self, !call.connectedOnce, !call.ended else { return }
            self.finish(call, reason: .timeout, tell: true, recordAs: .outgoing)
        })
        AppLog.info("call", "Calling, video \(video)")
    }

    /// Starts a call to everyone in a group. It rings them all; each who accepts connects to each other person already there.
    func startGroup(_ groupID: String, video: Bool) async throws {
        guard let info = group(groupID) else { throw CallStartError.notInGroup }
        guard active == nil else { throw CallStartError.alreadyInCall }
        guard messenger().isLive else { throw CallStartError.offline }
        let relays = await messenger().relayServers() ?? []
        guard !relays.isEmpty || directAllowed() else { throw CallStartError.needsRelay }
        guard await permissions(video) else { throw CallStartError.media(.microphoneDenied) }
        guard active == nil else { throw CallStartError.alreadyInCall }
        guard !info.members.isEmpty else { throw CallStartError.notInGroup }

        let uuid = UUID()
        let call = Active(uuid: uuid, callID: uuid.uuidString.lowercased(), groupID: groupID, name: info.name, tone: info.tone, video: video, startedHere: true, joined: true)
        call.members = Dictionary(uniqueKeysWithValues: info.members.map { ($0.accountID, $0) })
        call.pending = Set(info.members.map(\.accountID))
        active = call; syncInbox()
        session = CallSession(id: call.uuid, name: info.name, tone: info.tone, isVideo: video, phase: .calling, isGroup: true)
        refreshParticipants()
        platform.reportOutgoing(callID: call.uuid, name: info.lockScreenName, video: video)
        await platform.audioReady(callID: call.uuid)
        guard !call.ended else { return }
        for member in info.members {
            await send(CallSignal(id: call.callID, video: video, group: groupID), kind: .callInvite, toMember: member)
        }
        call.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.ring ?? 45))
            guard !Task.isCancelled, let self, !call.connectedOnce, !call.ended else { return }
            self.finish(call, reason: .timeout, tell: true, recordAs: .outgoing)
        })
        AppLog.info("call", "Calling a group, video \(video)")
    }

    /// Joins a group call someone started that this phone did not answer.
    func joinGroup(_ groupID: String, callID: String, video: Bool) async throws {
        guard let info = group(groupID), let uuid = UUID(uuidString: callID) else { throw CallStartError.notInGroup }
        guard active == nil else { throw CallStartError.alreadyInCall }
        guard messenger().isLive else { throw CallStartError.offline }
        let relays = await messenger().relayServers() ?? []
        guard !relays.isEmpty || directAllowed() else { throw CallStartError.needsRelay }
        guard await permissions(video) else { throw CallStartError.media(.microphoneDenied) }
        guard active == nil else { throw CallStartError.alreadyInCall }
        joinable[groupID] = nil
        let call = Active(uuid: UUID(), callID: uuid.uuidString.lowercased(), groupID: groupID, name: info.name, tone: info.tone, video: video, startedHere: false, joined: true)
        call.members = Dictionary(uniqueKeysWithValues: info.members.map { ($0.accountID, $0) })
        active = call; syncInbox()
        session = CallSession(id: call.uuid, name: info.name, tone: info.tone, isVideo: video, phase: .connecting, isGroup: true)
        platform.reportOutgoing(callID: call.uuid, name: info.lockScreenName, video: video)
        await platform.audioReady(callID: call.uuid)
        guard !call.ended else { return }
        await announceJoin(call)
        call.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.joinWait ?? 10))
            guard !Task.isCancelled, let self, !call.connectedOnce, !call.ended else { return }
            self.finish(call, reason: nil, tell: false, recordAs: nil)
            self.session = nil
        })
    }

    private static func newKey() throws -> Data {
        var key = Data(count: 32)
        guard key.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { throw CallStartError.sending }
        return key
    }

    /// Only through the relay whenever there is one, unless the person has chosen to connect directly.
    private func relayOnly(with relays: [RelayServer]) -> Bool { !relays.isEmpty && !directAllowed() }

    /// Builds the media for a leg, makes its offer and sends it.
    private func offer(to leg: Leg, in call: Active, video: Bool, relays: [RelayServer]) async throws {
        let media = makeMedia()
        leg.media = media
        attachWaitingViews(to: leg, in: call)
        let offer = try await media.makeOffer(video: video, relays: relays, relayOnly: relayOnly(with: relays), key: leg.key)
        guard !call.ended, !leg.closed else { media.close(); return }
        watch(leg, media, in: call)
        var signal = CallSignal(id: call.callID, sdp: offer, video: video, key: leg.key)
        signal.group = call.groupID
        var payload = Payload(kind: .callOffer, call: signal)
        payload.at = now().timeIntervalSince1970
        try await messenger().send(payload, to: leg.peerID, spread: 0, deliveryKey: leg.deliveryKey)
        AppLog.info("call", "Sent: callOffer")
    }

    // MARK: What arrives

    func handle(_ signal: CallSignal, kind: Payload.Kind, at sentAt: Double?, from accountID: String) async {
        // How long it took to get here: the time between the other phone sending and this phone reading it (both clocks are
        // set by the network, so it is good to a fraction of a second). Counts only: no names, no ids.
        let age = sentAt.map { String(format: "%.1f s after it was sent", Date().timeIntervalSince1970 - $0) } ?? "time sent unknown"
        AppLog.info("call", "Arrived: \(kind.rawValue), \(age), app \(active == nil ? "no call" : "in a call")")
        switch kind {
        case .callOffer: await offerArrived(signal, at: sentAt, from: accountID)
        case .callAnswer: await answerArrived(signal, from: accountID)
        case .callCandidates: await candidatesArrived(signal, from: accountID)
        case .callEnd: endArrived(signal, from: accountID)
        case .callUpdate: await updateArrived(signal, from: accountID)
        case .callUpdateAnswer: await updateAnswerArrived(signal, from: accountID)
        case .callState: await stateArrived(signal, from: accountID)
        case .callInvite: await inviteArrived(signal, at: sentAt, from: accountID)
        case .callJoin: await joinArrived(signal, from: accountID)
        case .callPresent: await presentArrived(signal, from: accountID)
        default: break
        }
    }

    private func offerArrived(_ signal: CallSignal, at sentAt: Double?, from accountID: String) async {
        if signal.group != nil { await groupOfferArrived(signal, from: accountID); return }
        // Only people we have chatted with, and not blocked, can ring this phone. Anyone else is ignored without a word.
        guard let who = peer(accountID), let sdp = signal.sdp, let key = signal.key, let uuid = UUID(uuidString: signal.id) else {
            endPlaceholder()
            return
        }
        let video = signal.video ?? false
        let sent = sentAt.map(Date.init(timeIntervalSince1970:)) ?? now()
        // The call is over by the time it arrives, for instance after the phone was off: a missed call, not a ring.
        if now().timeIntervalSince(sent) > limits.staleOffer || sent.timeIntervalSince(now()) > 300 {
            record(CallRecord(name: who.name, tone: who.tone, direction: .missed, isVideo: video, time: Self.clock(now()), accountID: accountID))
            endPlaceholder()
            return
        }
        // A muted chat, with calls from muted chats turned off: no ring, just a missed call in the list.
        if who.muted && !ringsWhenMuted {
            record(CallRecord(name: who.name, tone: who.tone, direction: .missed, isVideo: video, time: Self.clock(now()), accountID: accountID))
            endPlaceholder()
            return
        }
        if let current = active {
            // Both phones called each other at once: the call with the lower ID goes ahead, so one call is made, not two.
            if !current.isGroup, current.startedHere, current.legs[accountID] != nil, !current.connectedOnce {
                if uuid.uuidString.lowercased() < current.callID { finish(current, reason: .cancelled, tell: true, recordAs: nil, report: true) }
                else { endPlaceholder(); return }
            } else if current.callID == signal.id {
                endPlaceholder()
                return
            } else {
                await send(CallSignal(id: signal.id, reason: .busy), kind: .callEnd, to: accountID)
                record(CallRecord(name: who.name, tone: who.tone, direction: .missed, isVideo: video, time: Self.clock(now()), accountID: accountID))
                endPlaceholder()
                return
            }
        }
        // If a ring came first, that call on the system's screen becomes this one.
        let screen = placeholder ?? uuid
        let call = Active(uuid: screen, callID: signal.id, groupID: nil, name: who.name, tone: who.tone, video: video, startedHere: false, joined: false)
        let leg = Leg(peerID: accountID, peer: who, deliveryKey: nil, makesOffer: false, key: key)
        leg.offer = sdp
        leg.offerAt = sent
        call.legs[accountID] = leg
        active = call; syncInbox()
        session = CallSession(id: screen, name: who.name, tone: who.tone, isVideo: video, phase: .incoming)
        refreshParticipants()
        if placeholder != nil {
            platform.updateIncoming(callID: screen, name: who.lockScreenName, video: video)
            placeholder = nil; syncInbox()
            placeholderTimeout?.cancel()
        } else {
            platform.reportIncoming(callID: screen, name: who.lockScreenName, video: video)
        }
        call.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.ring ?? 45))
            guard !Task.isCancelled, let self, !call.joined, !call.ended else { return }
            self.finish(call, reason: nil, tell: false, recordAs: .missed)
        })
        AppLog.info("call", "Incoming, video \(video)")
        // An answer that came first (the person answered on the system's screen before the offer was read) is carried out.
        if pendingAnswer == screen { pendingAnswer = nil; await answer(screen) }
    }

    @ObservationIgnored private var pendingAnswer: UUID?

    private func answerArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, let leg = call.legs[accountID], leg.makesOffer, !leg.answered,
              let sdp = signal.sdp, let media = leg.media else { return }
        leg.answered = true
        if !call.isGroup { session?.phase = .connecting }
        refreshParticipants()
        do {
            try await media.apply(answer: sdp)
            if !leg.remoteCandidates.isEmpty { await media.add(candidates: leg.remoteCandidates); leg.remoteCandidates = [] }
        } catch {
            legFailed(leg, in: call)
        }
    }

    private func candidatesArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, let leg = call.legs[accountID], let candidates = signal.candidates else { return }
        if let media = leg.media, leg.answered {
            await media.add(candidates: candidates)
        } else {
            leg.remoteCandidates += candidates
        }
    }

    private func endArrived(_ signal: CallSignal, from accountID: String) {
        guard let call = active, call.callID == signal.id else { return }
        if call.isGroup {
            guard call.members[accountID] != nil else { return }
            // The person who rang gave up (or ran out of patience) before this phone answered: the ringing stops.
            if !call.joined {
                if invitedBy[call.callID] == accountID { finish(call, reason: nil, tell: false, recordAs: .missed) }
                return
            }
            // Someone said no, or left. Their connection closes; the call goes on for everyone else.
            call.pending.remove(accountID)
            if let leg = call.legs[accountID] { closeLeg(leg, in: call) }
            refreshParticipants()
            checkEmpty(call)
            return
        }
        guard call.legs[accountID] != nil else { return }
        let direction: CallRecord.Direction = call.startedHere ? .outgoing : (call.connectedOnce ? .incoming : .missed)
        finish(call, reason: nil, tell: false, recordAs: direction)
    }

    // MARK: Changing a call that is running

    private func updateArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, let leg = call.legs[accountID], leg.answered, let sdp = signal.sdp, let media = leg.media else { return }
        do {
            // The side that sent the first offer keeps its own when both change the call at once; the other gives way.
            let answer = try await media.accept(update: sdp, polite: !leg.makesOffer, addVideo: leg.agreedVideo && !media.sendsVideo)
            guard let answer else { return }
            if leg.agreedVideo, !call.video { call.video = true; session?.isVideo = true }
            await send(CallSignal(id: call.callID, sdp: answer), kind: .callUpdateAnswer, to: leg)
            if !leg.remoteCandidates.isEmpty { await media.add(candidates: leg.remoteCandidates); leg.remoteCandidates = [] }
        } catch {
            AppLog.error("call", "A call change was refused: \(type(of: error))")
        }
    }

    private func updateAnswerArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, let leg = call.legs[accountID], let sdp = signal.sdp, let media = leg.media else { return }
        do { try await media.apply(updateAnswer: sdp) }
        catch { AppLog.error("call", "A call change's answer was refused: \(type(of: error))") }
    }

    /// The network changed (Wi-Fi to cellular, or back). The routes the call was using may be gone, so each connection
    /// looks for new ones, without anyone noticing more than a moment of silence.
    func networkChanged() {
        guard let call = active, call.joined else { return }
        for leg in call.legs.values where leg.answered && !leg.closed {
            refreshRoute(leg, in: call)
        }
        updateReconnecting()
    }

    private func refreshRoute(_ leg: Leg, in call: Active) {
        guard let media = leg.media, leg.answered, !leg.closed else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let offer = try await media.makeUpdate(restartRoute: true, addVideo: false)
                guard !call.ended, !leg.closed else { return }
                await self.send(CallSignal(id: call.callID, sdp: offer), kind: .callUpdate, to: leg)
                AppLog.info("call", "Looking for a new route")
            } catch {
                AppLog.error("call", "Couldn't look for a new route: \(type(of: error))")
            }
        }
    }

    // MARK: State: camera, mute, and switching to video

    private func stateArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, let leg = call.legs[accountID] else { return }
        if let camera = signal.camera { leg.remoteCameraOff = !camera }
        if let muted = signal.muted { leg.remoteMuted = muted }
        refreshParticipants()
        guard let ask = signal.ask, !call.isGroup else { return }
        switch ask {
        case .ask:
            if session?.videoRequest == .toThem {
                // Both asked at once: it is agreed. The one with the lower ID makes the offer.
                leg.agreedVideo = true
                if myID < accountID { await offerVideo(to: leg, in: call) }
                else { await send(CallSignal(id: call.callID, ask: .accept), kind: .callState, to: leg) }
            } else if !call.video {
                session?.videoRequest = .fromThem
                onVideoRequest?(session?.name ?? "")
            }
        case .accept:
            guard session?.videoRequest == .toThem else { return }
            leg.agreedVideo = true
            await offerVideo(to: leg, in: call)
        case .decline:
            session?.videoRequest = nil
            session?.videoDeclined = true
        case .cancel:
            // They took the request back (a slip of the finger): the question goes away, with its alert if one was shown.
            guard session?.videoRequest == .fromThem else { return }
            session?.videoRequest = nil
            onVideoRequestCancelled?()
            AppLog.info("call", "The video request was taken back")
        }
    }

    private func offerVideo(to leg: Leg, in call: Active) async {
        guard let media = leg.media else { return }
        do {
            let offer = try await media.makeUpdate(restartRoute: false, addVideo: true)
            call.video = true
            session?.isVideo = true
            session?.videoRequest = nil
            await send(CallSignal(id: call.callID, sdp: offer), kind: .callUpdate, to: leg)
            AppLog.info("call", "Switching to video")
        } catch {
            session?.videoRequest = nil
            AppLog.error("call", "Couldn't switch to video: \(type(of: error))")
        }
    }

    /// The person taps Video on an audio call. The other person is asked; nothing is sent until they say yes. Tapping it again
    /// while waiting takes the request back.
    func requestVideo() async {
        if session?.videoRequest == .toThem { await cancelVideoRequest(); return }
        guard let call = active, !call.isGroup, !call.video, call.joined, let leg = call.legs.values.first, leg.connected,
              session?.videoRequest == nil else { return }
        guard await permissions(true) else { callProblem(.media(.cameraDenied)); return }
        session?.videoDeclined = false
        session?.videoRequest = .toThem
        await send(CallSignal(id: call.callID, ask: .ask), kind: .callState, to: leg)
    }

    /// Takes back a request that has not been answered. The other phone stops asking; nothing else changes.
    private func cancelVideoRequest() async {
        guard let call = active, !call.isGroup, let leg = call.legs.values.first else { return }
        session?.videoRequest = nil
        session?.videoDeclined = false
        await send(CallSignal(id: call.callID, ask: .cancel), kind: .callState, to: leg)
        AppLog.info("call", "Video request taken back")
    }

    /// The person answers "wants to switch to video".
    func respondToVideo(accept: Bool) async {
        guard let call = active, !call.isGroup, session?.videoRequest == .fromThem, let leg = call.legs.values.first else { return }
        session?.videoRequest = nil
        if accept, await permissions(true) {
            leg.agreedVideo = true
            await send(CallSignal(id: call.callID, ask: .accept), kind: .callState, to: leg)
        } else {
            await send(CallSignal(id: call.callID, ask: .decline), kind: .callState, to: leg)
        }
    }

    /// A problem to tell the person about, set by whoever owns the screen.
    @ObservationIgnored var onProblem: ((CallStartError) -> Void)?
    private func callProblem(_ error: CallStartError) { onProblem?(error) }

    /// The app went to the background or came back. iOS stops the camera in the background, so it is paused first and the
    /// other people are told, rather than showing them a frozen picture.
    func appInBackground(_ background: Bool) {
        guard let call = active, call.video, call.inBackground != background else { return }
        call.inBackground = background
        // In a floating window (iOS 16 and later) the camera can keep running; when it can't, it is paused here, and if
        // iOS takes it away anyway `cameraInterrupted` does the same.
        if background, call.legs.values.contains(where: { $0.media?.cameraSurvivesBackground == true }) { return }
        applyCameraPause(call, paused: background)
    }

    /// iOS took the camera away, or gave it back.
    func cameraInterrupted(_ interrupted: Bool) {
        guard let call = active, call.video else { return }
        // The camera is given back only while the app is in front. Otherwise starting it just gets it taken away again.
        applyCameraPause(call, paused: interrupted || !appActive
                         || call.inBackground && !(call.legs.values.contains { $0.media?.cameraSurvivesBackground == true }))
    }

    func audioOptions() -> [CallAudioOption] { CallAudioRoutes.options() }

    func chooseAudio(_ option: CallAudioOption) {
        AppLog.info("call", "Sound sent to \(option.kind == .device ? "a connected device" : option.id)")
        CallAudioRoutes.choose(option)
        audioRouteChanged()
    }

    /// The sound's route changed (earbuds in or out, the loudspeaker chosen, the system's list used): the call screen follows.
    func audioRouteChanged(reason: Int? = nil) {
        guard session != nil else { return }
        if let reason { AppLog.info("call", "Audio route changed, reason \(reason): \(CallAudioRoutes.describe())") }
        let audio = AVAudioSession.sharedInstance()
        let outputs = audio.currentRoute.outputs
        let external: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay, .carAudio, .usbAudio]
        let externalOutput = outputs.first { external.contains($0.portType) }
        let available = CallAudioRoutes.hasDevices()
        let route: CallSession.AudioRoute = outputs.contains { $0.portType == .builtInSpeaker } ? .speaker : externalOutput != nil ? .external : .ear
        session?.route = route
        session?.routeName = externalOutput?.portName
        session?.externalAudio = externalOutput != nil || available
        session?.speaker = route == .speaker
    }

    /// Whether the app is in front. The camera can only run then (or in a floating window).
    @ObservationIgnored private var appActive = true

    /// The app came to the front or went away from it. When it comes back, a camera that iOS took away is started again,
    /// including after answering from the lock screen, when the app was never fully "in the background".
    func appActivity(_ active: Bool) {
        appActive = active
        guard active, let call = self.active, call.video, call.cameraPaused else { return }
        let stillBlocked = call.inBackground && !(call.legs.values.contains { $0.media?.cameraSurvivesBackground == true })
        if !stillBlocked { applyCameraPause(call, paused: false) }
    }

    private func applyCameraPause(_ call: Active, paused: Bool) {
        guard call.cameraPaused != paused else { return }
        AppLog.info("call", "Camera \(paused ? "paused" : "resumed"), app \(appActive ? "in front" : "away")")
        call.cameraPaused = paused
        for leg in call.legs.values { leg.media?.setCameraPaused(paused) }
        if !call.cameraOff { broadcast(CallSignal(id: call.callID, camera: !paused), in: call) }
    }

    // MARK: Groups

    private func inviteArrived(_ signal: CallSignal, at sentAt: Double?, from accountID: String) async {
        guard let groupID = signal.group, let uuid = UUID(uuidString: signal.id), let info = group(groupID),
              let inviter = info.members.first(where: { $0.accountID == accountID }) else { endPlaceholder(); return }
        let video = signal.video ?? false
        let sent = sentAt.map(Date.init(timeIntervalSince1970:)) ?? now()
        if now().timeIntervalSince(sent) > limits.staleOffer || sent.timeIntervalSince(now()) > 300 {
            record(CallRecord(name: info.name, tone: info.tone, direction: .missed, isVideo: video, time: Self.clock(now()), groupID: groupID))
            endPlaceholder()
            return
        }
        // A muted group, with calls from muted chats turned off: no ring. The call can still be joined from the chat.
        if info.muted && !ringsWhenMuted && active == nil {
            record(CallRecord(name: info.name, tone: info.tone, direction: .missed, isVideo: video, time: Self.clock(now()), groupID: groupID))
            joinable[groupID] = Joinable(callID: signal.id, video: video, since: sent)
            endPlaceholder()
            return
        }
        if let current = active {
            if current.callID != signal.id {
                await send(CallSignal(id: signal.id, reason: .busy, group: groupID), kind: .callEnd, to: accountID, deliveryKey: inviter.deliveryKey)
                joinable[groupID] = Joinable(callID: signal.id, video: video, since: sent)
            }
            endPlaceholder()
            return
        }
        let screen = placeholder ?? uuid
        let call = Active(uuid: screen, callID: signal.id, groupID: groupID, name: info.name, tone: info.tone, video: video, startedHere: false, joined: false)
        call.members = Dictionary(uniqueKeysWithValues: info.members.map { ($0.accountID, $0) })
        active = call; syncInbox()
        invitedBy[signal.id] = accountID
        session = CallSession(id: screen, name: info.name, tone: info.tone, isVideo: video, phase: .incoming, isGroup: true)
        session?.invitedBy = inviter.name
        if placeholder != nil {
            platform.updateIncoming(callID: screen, name: info.lockScreenName, video: video)
            placeholder = nil; syncInbox()
            placeholderTimeout?.cancel()
        } else {
            platform.reportIncoming(callID: screen, name: info.lockScreenName, video: video)
        }
        call.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.ring ?? 45))
            guard !Task.isCancelled, let self, !call.joined, !call.ended else { return }
            self.finish(call, reason: nil, tell: false, recordAs: .missed)
        })
        joinable[groupID] = Joinable(callID: signal.id, video: video, since: sent)
        AppLog.info("call", "Incoming group call, video \(video)")
        if pendingAnswer == screen { pendingAnswer = nil; await answer(screen) }
    }

    /// Who invited this phone to a group call, to tell them if it says no.
    @ObservationIgnored private var invitedBy: [String: String] = [:]

    /// Tells every member of the group this phone is in the call. Whoever is already there answers it.
    private func announceJoin(_ call: Active) async {
        guard let groupID = call.groupID else { return }
        for member in call.members.values {
            await send(CallSignal(id: call.callID, group: groupID), kind: .callJoin, toMember: member)
        }
    }

    private func joinArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, call.joined, call.groupID == signal.group,
              let member = call.members[accountID] else { return }
        if let old = call.legs[accountID] {
            // They came back (the app was restarted, for instance): the old connection is replaced.
            closeLeg(old, in: call)
        }
        call.pending.remove(accountID)
        if call.legs.count + 1 >= limits.maxGroup {
            await send(CallSignal(id: call.callID, reason: .busy, group: call.groupID), kind: .callEnd, toMember: member)
            return
        }
        if myID < accountID { await beginLeg(with: member, in: call) }
        else { await send(CallSignal(id: call.callID, group: call.groupID), kind: .callPresent, toMember: member) }
    }

    private func presentArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, call.joined, call.groupID == signal.group,
              let member = call.members[accountID], call.legs[accountID] == nil, myID < accountID else { return }
        call.pending.remove(accountID)
        guard call.legs.count + 1 < limits.maxGroup else { return }
        await beginLeg(with: member, in: call)
    }

    /// This phone makes the offer to a member who is in the call.
    private func beginLeg(with member: GroupCallMember, in call: Active) async {
        guard let key = try? Self.newKey() else { return }
        let who = CallPeer(name: member.name, tone: member.tone, lockScreenName: member.name)
        let leg = Leg(peerID: member.accountID, peer: who, deliveryKey: member.deliveryKey, makesOffer: true, key: key)
        call.legs[member.accountID] = leg
        refreshParticipants()
        let relays = await messenger().relayServers() ?? []
        do { try await offer(to: leg, in: call, video: call.video, relays: relays) }
        catch { legFailed(leg, in: call) }
    }

    /// A member's offer, in a group call this phone has joined.
    private func groupOfferArrived(_ signal: CallSignal, from accountID: String) async {
        guard let call = active, call.callID == signal.id, call.joined, call.groupID == signal.group, let member = call.members[accountID],
              let sdp = signal.sdp, let key = signal.key else { return }
        if let old = call.legs[accountID] { closeLeg(old, in: call) }
        call.pending.remove(accountID)
        let who = CallPeer(name: member.name, tone: member.tone, lockScreenName: member.name)
        let leg = Leg(peerID: accountID, peer: who, deliveryKey: member.deliveryKey, makesOffer: false, key: key)
        leg.offer = sdp
        call.legs[accountID] = leg
        refreshParticipants()
        let relays = await messenger().relayServers() ?? []
        await accept(leg, in: call, relays: relays)
    }

    // MARK: A ring before the message

    /// The call that was reported to the system when a ring came before its message was read.
    @ObservationIgnored private var placeholder: UUID?
    /// Told when a call starts or ends, so the app keeps collecting messages for exactly as long as there is one. The
    /// other side's hang-up, its request for video and its camera changes all arrive as messages, and the phone may be
    /// locked, or the screen away from the call, when they do.
    @ObservationIgnored var onInboxNeeded: ((Bool) -> Void)?
    /// For tests: no waiting before a camera or mute notice goes, and no holding of the "Call ended" screen.
    nonisolated(unsafe) static var instantNotices = false
    /// The other person asked to switch to video. Told with their name, so a phone whose screen is elsewhere can say so.
    @ObservationIgnored var onVideoRequest: ((String) -> Void)?
    /// The other person took their video request back.
    @ObservationIgnored var onVideoRequestCancelled: (() -> Void)?
    private func syncInbox() { onInboxNeeded?(active != nil || placeholder != nil) }
    @ObservationIgnored private var placeholderTimeout: Task<Void, Never>?

    /// A ring arrived (Apple's VoIP push). The system insists that every ring is reported as an incoming call at once, so
    /// a call is reported now with no name, `collect` brings in the messages, and the call's offer makes it the real one.
    func ringArrived(collect: @escaping () async -> Void) {
        if active != nil || placeholder != nil {
            // Already ringing or on a call: report it and end it at once, as the system requires.
            let spare = UUID()
            platform.reportIncoming(callID: spare, name: "WireDog", video: false)
            platform.reportEnded(callID: spare)
            return
        }
        let id = UUID()
        placeholder = id; syncInbox()
        platform.reportIncoming(callID: id, name: "WireDog", video: false)
        Task { await collect() }
        placeholderTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.placeholder == id else { return }
            self.endPlaceholder()
        }
    }

    private func endPlaceholder() {
        guard let id = placeholder else { return }
        placeholder = nil; syncInbox()
        placeholderTimeout?.cancel()
        platform.reportEnded(callID: id)
    }

    // MARK: The person's choices

    func answer(_ id: UUID) async {
        guard let call = active, call.uuid == id, !call.startedHere, !call.joined, !call.ended else {
            // The system's screen was answered before the offer was read: carry it out when it arrives.
            if active == nil { pendingAnswer = id }
            return
        }
        call.joined = true
        if let groupID = call.groupID { joinable[groupID] = nil }
        tellOtherDevices(call)
        session?.phase = .connecting
        let relays = await messenger().relayServers() ?? []
        guard !relays.isEmpty || directAllowed(), await permissions(call.video) else {
            finish(call, reason: .failed, tell: true, recordAs: .missed)
            return
        }
        await platform.audioReady(callID: call.uuid)
        guard !call.ended else { return }
        if call.isGroup {
            // Everyone in the group is told; those already in the call connect to this phone.
            await announceJoin(call)
            call.tasks.append(Task { [weak self] in
                try? await Task.sleep(for: .seconds(self?.limits.joinWait ?? 10))
                guard !Task.isCancelled, let self, !call.connectedOnce, !call.ended else { return }
                self.finish(call, reason: nil, tell: false, recordAs: .missed)
            })
        } else if let leg = call.legs.values.first {
            await accept(leg, in: call, relays: relays)
        }
    }

    /// Takes a leg's offer and sends the answer.
    private func accept(_ leg: Leg, in call: Active, relays: [RelayServer]) async {
        guard let offer = leg.offer else { return }
        do {
            let media = makeMedia()
            leg.media = media
            attachWaitingViews(to: leg, in: call)
            let answer = try await media.accept(offer: offer, video: call.video, relays: relays, relayOnly: relayOnly(with: relays), key: leg.key)
            guard !call.ended, !leg.closed else { media.close(); return }
            watch(leg, media, in: call)
            leg.answered = true
            await send(CallSignal(id: call.callID, sdp: answer), kind: .callAnswer, to: leg)
            if !leg.remoteCandidates.isEmpty { await media.add(candidates: leg.remoteCandidates); leg.remoteCandidates = [] }
        } catch {
            legFailed(leg, in: call)
        }
    }

    /// The person tapped Accept on this app's screen. The system is told, and it answers back, which turns the audio on.
    func requestAnswer() {
        guard let call = active, !call.startedHere, !call.joined, !call.ended else { return }
        platform.requestAnswer(callID: call.uuid)
    }

    /// The person tapped Decline or End. The system is told, and it answers back.
    func end() {
        guard let call = active else { return }
        platform.requestEnd(callID: call.uuid)
    }

    /// Declines a call that is ringing, or ends one that is running.
    private func endNow() {
        guard let call = active else { return }
        if !call.startedHere, !call.joined {
            tellOtherDevices(call)
            if call.isGroup, let inviter = invitedBy[call.callID], let member = call.members[inviter] {
                // Only the person who rang is told.
                Task { await send(CallSignal(id: call.callID, reason: .declined, group: call.groupID), kind: .callEnd, toMember: member) }
                finish(call, reason: nil, tell: false, recordAs: .missed)
            } else {
                finish(call, reason: .declined, tell: true, recordAs: .missed)
            }
        } else if call.startedHere, !call.connectedOnce {
            finish(call, reason: .cancelled, tell: true, recordAs: .outgoing)
        } else {
            finish(call, reason: .hangup, tell: true, recordAs: call.startedHere ? .outgoing : .incoming)
        }
    }

    /// This person's other devices stop ringing when this one answers or declines. Best effort and quiet: a device that is
    /// away (its phone locked, its app closed) may ring until the call times out.
    private func tellOtherDevices(_ call: Active) {
        guard !call.startedHere, !messenger().otherDevices().isEmpty else {
            AppLog.info("call", "No other device to tell")
            return
        }
        var payload = Payload(kind: .callEnd, call: CallSignal(id: call.callID, reason: .handledElsewhere, group: call.groupID))
        payload.at = now().timeIntervalSince1970
        payload.synced = true
        let sender = messenger()
        Task { await sender.syncToOtherDevices(payload) }
    }

    /// Another of this person's devices answered or declined the call that is ringing here.
    func handledElsewhere(_ signal: CallSignal) {
        guard let call = active, call.callID == signal.id, !call.startedHere, !call.joined else { return }
        AppLog.info("call", "Answered or declined on another device")
        finish(call, reason: nil, tell: false, recordAs: nil)
    }

    private func systemEnded(_ id: UUID) {
        guard let call = active, call.uuid == id else { return }
        endNow()
    }

    func setMuted(_ muted: Bool) { setMuted(muted, systemID: nil) }

    private func setMuted(_ muted: Bool, systemID: UUID?) {
        guard let call = active, systemID == nil || systemID == call.uuid else { return }
        call.muted = muted
        for leg in call.legs.values { leg.media?.setMuted(muted) }
        session?.muted = muted
        broadcast(CallSignal(id: call.callID, muted: muted), in: call)
    }

    func setSpeaker(_ on: Bool) {
        active?.legs.values.first?.media?.setSpeaker(on)
        session?.speaker = on
    }

    func setCamera(off: Bool) {
        guard let call = active else { return }
        call.cameraOff = off
        for leg in call.legs.values { leg.media?.setVideoEnabled(!off) }
        session?.cameraOff = off
        broadcast(CallSignal(id: call.callID, camera: !off && !call.cameraPaused), in: call)
    }

    func switchCamera() { active?.legs.values.first?.media?.switchCamera() }

    // The call screen appears before the call's media exists (it is built once the system's call audio is on), so a video
    // view that asks to show something too early waits, and is connected as soon as the media is there.
    private struct WaitingView {
        weak var view: UIView?
        var accountID: String?
    }
    @ObservationIgnored private var waitingRemote: [WaitingView] = []
    @ObservationIgnored private var waitingLocal: [WaitingView] = []

    func showRemoteVideo(in view: UIView) {
        if let media = active?.legs.values.sorted(by: { $0.peerID < $1.peerID }).first?.media { media.showRemoteVideo(in: view) }
        else { waitingRemote.append(WaitingView(view: view, accountID: nil)) }
    }

    func showRemoteVideo(of accountID: String, in view: UIView) {
        if let media = active?.legs[accountID]?.media { media.showRemoteVideo(in: view) }
        else { waitingRemote.append(WaitingView(view: view, accountID: accountID)) }
    }

    func showLocalVideo(in view: UIView) {
        if let media = active?.legs.values.first?.media { media.showLocalVideo(in: view) }
        else { waitingLocal.append(WaitingView(view: view, accountID: nil)) }
    }

    /// A leg's media now exists: the views that were waiting for it are connected.
    private func attachWaitingViews(to leg: Leg, in call: Active) {
        guard let media = leg.media else { return }
        for waiting in waitingRemote where waiting.accountID == nil || waiting.accountID == leg.peerID {
            if let view = waiting.view { media.showRemoteVideo(in: view) }
        }
        waitingRemote.removeAll { $0.accountID == nil || $0.accountID == leg.peerID }
        // This phone's own picture is drawn once, however many connections the call has.
        for waiting in waitingLocal { if let view = waiting.view { media.showLocalVideo(in: view) } }
        waitingLocal = []
    }

    // MARK: Running a call

    /// Listens to a leg's media: candidates to send, the connection coming up, dropping and failing.
    private func watch(_ leg: Leg, _ media: CallMedia, in call: Active) {
        // A connection that never comes up is given up on.
        leg.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.connect ?? 30))
            guard !Task.isCancelled, let self, !call.ended, !leg.closed, !leg.connected else { return }
            self.legFailed(leg, in: call)
        })
        leg.tasks.append(Task { [weak self] in
            for await event in media.events {
                guard let self, !call.ended, !leg.closed else { return }
                switch event {
                case .candidate(let candidate): self.queue(candidate, for: leg, in: call)
                case .connected: self.connected(leg, in: call)
                case .disconnected: self.dropped(leg, in: call)
                case .failed(let why):
                    AppLog.error("call", "Call media failed: \(why)")
                    // A connection that had been working and then failed is given the same chance to come back as one that dropped.
                    if leg.connected, why == CallMediaEvent.connectionFailed { self.dropped(leg, in: call) }
                    else { self.legFailed(leg, in: call) }
                }
            }
        })
    }

    private func queue(_ candidate: CallCandidate, for leg: Leg, in call: Active) {
        leg.outbox.append(candidate)
        guard leg.outbox.count == 1 else { return }
        leg.tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.candidateBatch ?? 0.15))
            guard let self, !call.ended, !leg.closed else { return }
            let batch = leg.outbox
            leg.outbox = []
            await self.send(CallSignal(id: call.callID, candidates: batch), kind: .callCandidates, to: leg)
        })
    }

    private func connected(_ leg: Leg, in call: Active) {
        leg.retry?.cancel(); leg.retry = nil
        leg.giveUp?.cancel(); leg.giveUp = nil
        let wasConnected = leg.connected
        leg.connected = true
        leg.connectedNow = true
        call.pending.remove(leg.peerID)
        refreshParticipants()
        updateReconnecting()
        guard !wasConnected, !call.connectedOnce else { return }
        call.connectedOnce = true
        session?.phase = .connected
        session?.connectedAt = now()
        // The speaker is set on purpose at the start of every call, never left as the last call had it. A video call
        // starts on the speaker (the phone is held away), unless headphones or Bluetooth are in use; an audio call starts
        // at the ear.
        let external = AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay, .carAudio, .usbAudio].contains($0.portType)
        }
        let wantsSpeaker = call.video && !external
        leg.media?.setSpeaker(wantsSpeaker)
        session?.speaker = wantsSpeaker
        audioRouteChanged()
        platform.reportConnected(callID: call.uuid)
        AppLog.info("call", "Connected")
    }

    /// The connection dropped. A new route is tried soon and then every few seconds; if nothing works in time, it ends.
    private func dropped(_ leg: Leg, in call: Active) {
        guard leg.connected, leg.retry == nil else { return }
        leg.connectedNow = false
        leg.retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.retryFirst ?? 3))
            while !Task.isCancelled, let self, !call.ended, !leg.closed, leg.retry != nil {
                self.refreshRoute(leg, in: call)
                try? await Task.sleep(for: .seconds(self.limits.retryEvery))
            }
        }
        updateReconnecting()
        startGrace(for: leg, in: call)
    }

    /// Gives a dropped connection this long to come back before giving up on it.
    private func startGrace(for leg: Leg, in call: Active) {
        leg.giveUp?.cancel()
        leg.giveUp = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.limits.reconnect ?? 25))
            guard !Task.isCancelled, let self, !call.ended, !leg.closed, !leg.connectedNow else { return }
            self.legFailed(leg, in: call)
        }
    }

    private func updateReconnecting() {
        guard let call = active else { return }
        session?.reconnecting = call.legs.values.contains { $0.retry != nil }
    }

    /// One connection failed. A one-to-one call ends; a group call carries on without that person.
    private func legFailed(_ leg: Leg, in call: Active) {
        guard !call.ended, !leg.closed else { return }
        if !call.isGroup {
            finish(call, reason: .failed, tell: true, recordAs: call.startedHere ? .outgoing : (call.connectedOnce ? .incoming : .missed))
            return
        }
        Task { await send(CallSignal(id: call.callID, reason: .failed, group: call.groupID), kind: .callEnd, to: leg) }
        closeLeg(leg, in: call)
        refreshParticipants()
        checkEmpty(call)
    }

    private func closeLeg(_ leg: Leg, in call: Active) {
        guard !leg.closed else { return }
        leg.closed = true
        leg.retry?.cancel(); leg.giveUp?.cancel()
        for task in leg.tasks { task.cancel() }
        leg.media?.close()
        if call.legs[leg.peerID] === leg { call.legs[leg.peerID] = nil }
        updateReconnecting()
    }

    /// A group call with nobody left in it ends.
    private func checkEmpty(_ call: Active) {
        guard call.isGroup, !call.ended, call.legs.isEmpty, call.pending.isEmpty, call.joined else { return }
        finish(call, reason: nil, tell: false, recordAs: call.connectedOnce ? (call.startedHere ? .outgoing : .incoming) : (call.startedHere ? .outgoing : .missed))
    }

    // MARK: Sending

    private func send(_ signal: CallSignal, kind: Payload.Kind, to accountID: String, deliveryKey: Data? = nil) async {
        var payload = Payload(kind: kind, call: signal)
        payload.at = now().timeIntervalSince1970
        do {
            if let deliveryKey { try await messenger().send(payload, to: accountID, spread: 0, deliveryKey: deliveryKey) }
            else { try await messenger().send(payload, to: accountID) }
            AppLog.info("call", "Sent: \(kind.rawValue)")
        } catch { AppLog.error("call", "A call message was not sent: \(type(of: error))") }
    }

    private func send(_ signal: CallSignal, kind: Payload.Kind, to leg: Leg) async {
        await send(signal, kind: kind, to: leg.peerID, deliveryKey: leg.deliveryKey)
    }

    private func send(_ signal: CallSignal, kind: Payload.Kind, toMember member: GroupCallMember) async {
        await send(signal, kind: kind, to: member.accountID, deliveryKey: member.deliveryKey)
    }

    /// A state notice (camera, mute) to everyone on the call.
    private func broadcast(_ signal: CallSignal, in call: Active) {
        // A camera or mute notice is only ever "the latest state", so several in a short time become one. (A camera that
        // was repeatedly taken away and given back once made a storm of them, and the server rightly slowed the account.)
        if signal.ask == nil, signal.sdp == nil, signal.camera != nil || signal.muted != nil {
            if let camera = signal.camera { call.pendingCamera = camera }
            if let muted = signal.muted { call.pendingMuted = muted }
            guard call.stateTask == nil else { return }
            // A camera pause is held back for a few seconds: iOS takes the camera away for up to three seconds when the app is
            // switched (for instance coming back from the floating window, which keeps it inactive for almost four), and the other person should not be told
            // "paused" for something that is over before they could notice.
            let wait = Self.instantNotices ? 0 : (signal.camera == false ? 4000 : 400)
            call.stateTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let self else { return }
                call.stateTask = nil
                guard !call.ended else { return }
                var camera = call.pendingCamera
                // Nothing to say if the camera is back to what they were last told.
                if camera == (call.lastSentCamera ?? true) { camera = nil }
                if let camera { call.lastSentCamera = camera }
                let muted = call.pendingMuted
                call.pendingCamera = nil
                call.pendingMuted = nil
                guard camera != nil || muted != nil else { return }
                let latest = CallSignal(id: call.callID, camera: camera, muted: muted)
                for leg in call.legs.values where leg.answered { Task { await self.send(latest, kind: .callState, to: leg) } }
            }
            return
        }
        for leg in call.legs.values where leg.answered {
            Task { await send(signal, kind: .callState, to: leg) }
        }
    }

    /// Ends the call here, says so to the other phones (when `tell`), writes it in the call list, and lets go of everything.
    private func finish(_ call: Active, reason: CallSignal.Reason? = nil, tell: Bool, recordAs: CallRecord.Direction?, report: Bool = true) {
        guard !call.ended else { return }
        call.ended = true
        CallAudioRoutes.reset()
        call.stateTask?.cancel()
        for task in call.tasks { task.cancel() }
        let legs = Array(call.legs.values)
        if tell, let reason {
            let id = call.callID, group = call.groupID
            for leg in legs {
                let target = leg
                Task { await send(CallSignal(id: id, reason: reason, group: group), kind: .callEnd, to: target) }
            }
            // A group call this phone started that nobody has joined yet: the ringing stops for everyone invited.
            for accountID in call.pending {
                if let member = call.members[accountID] {
                    Task { await send(CallSignal(id: id, reason: reason == .hangup ? .cancelled : reason, group: group), kind: .callEnd, toMember: member) }
                }
            }
        }
        for leg in legs {
            leg.closed = true
            leg.retry?.cancel(); leg.giveUp?.cancel()
            for task in leg.tasks { task.cancel() }
            // The loudspeaker choice must not carry over into the next call.
            leg.media?.setSpeaker(false)
            leg.media?.close()
        }
        if report { platform.reportEnded(callID: call.uuid) }
        // Nobody is left to join once this phone, the last to know, has seen the call end with everyone gone.
        if let groupID = call.groupID, call.connectedOnce, call.legs.isEmpty || reason == nil { joinable[groupID] = nil }
        if let recordAs {
            let first = legs.first
            let length = call.connectedOnce ? session?.connectedAt.map { now().timeIntervalSince($0) } : nil
            record(CallRecord(name: call.name, tone: call.tone, direction: recordAs, isVideo: call.video, time: Self.clock(now()),
                              accountID: call.isGroup ? nil : first?.peerID, groupID: call.groupID, duration: length))
        }
        invitedBy[call.callID] = nil
        waitingRemote = []
        waitingLocal = []
        if active === call {
            active = nil
            syncInbox()
            // The other side ended it (or it failed): the screen says so for a moment instead of just going blank.
            if !tell, reason == nil, appActive, !Self.instantNotices, var ended = session, ended.phase != .incoming {
                ended.phase = .ended
                ended.reconnecting = false
                session = ended
                let endedID = ended.id
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1.5))
                    if self?.session?.id == endedID, self?.session?.phase == .ended { self?.session = nil }
                }
            } else {
                session = nil
            }
        }
        AppLog.info("call", "Ended, reason \(reason?.rawValue ?? "from the other phone"), told \(tell && reason != nil ? legs.count : 0) phone(s), was connected \(call.connectedOnce)")
    }

    /// Gives up on a call when this phone is going away (the account moved, the app is signing out).
    func endEverything() {
        if let call = active { finish(call, reason: .hangup, tell: false, recordAs: nil) }
    }

    // MARK: What the screen shows

    private func refreshParticipants() {
        guard let call = active, session != nil else { return }
        var people: [CallParticipant] = []
        for leg in call.legs.values.sorted(by: { $0.peerID < $1.peerID }) {
            let state: CallParticipant.State = leg.connected ? .connected : (call.joined || call.startedHere ? .connecting : .ringing)
            people.append(CallParticipant(id: leg.peerID, name: leg.peer.name, tone: leg.peer.tone, state: state, cameraOff: leg.remoteCameraOff, muted: leg.remoteMuted))
        }
        for accountID in call.pending.sorted() where call.legs[accountID] == nil {
            if let member = call.members[accountID] { people.append(CallParticipant(id: accountID, name: member.name, tone: member.tone, state: .ringing)) }
        }
        session?.participants = people
    }

    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
