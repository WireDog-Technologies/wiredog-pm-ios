import CryptoKit
import Foundation
import LibSignalClient

/// What one person says to another, before encryption.
struct Payload: Codable, Equatable {
    enum Kind: String, Codable {
        case request, accept, text, typing, typingStopped, delivered, read, timer, delete
        /// A view-once photo or video was opened. `ids` are the messages. The sender's copy then shows "Opened".
        case viewed
        /// A reaction. `id` is the message, `text` the emoji, or empty to take the reaction away.
        case react
        /// A new text for one of the sender's messages. `id` is the message.
        case edit
        /// Never sent: this phone noticed that someone's safety number changed.
        case identityChanged
        /// Never sent: a message arrived that this phone could not open. The app asks the sender to send it again.
        case undecryptable
        /// "I couldn't open what you sent me. I have started a fresh conversation with you: please send it again."
        case retryRequest
        /// Never sent: a first message was refused because it repeats one already seen. The app asks the sender to send
        /// it again, without starting the conversation over.
        case repeatRefused
        /// Between this person's own devices: the Recovery Key that is now current.
        case recoveryKey
        /// Someone changed their display name. `name` is the new one.
        case profile
        /// An invitation to a group: `state` is the group as it stands. The person chooses whether to join.
        case groupInvite
        /// The invited person joined. Sent to whoever invited them, who then adds them for everyone.
        case groupAccept
        /// The invited person said no. Sent to whoever invited them, so the group can note it.
        case groupDecline
        /// A change to a group: `state` is the group after it.
        case groupUpdate
        /// "Send me the group as you have it." Sent when a phone finds it is out of step.
        case groupSync
        /// The reply: the group as the sender has it. Taken from an admin, to catch up.
        case groupSnapshot
        /// A call: the caller's offer (it also rings a locked phone), the answer, how each side can be reached, and the end.
        case callOffer, callAnswer, callCandidates, callEnd
        /// A change to a call that is running: a new offer (a new route after the network changed, or video added) and its answer.
        case callUpdate, callUpdateAnswer
        /// What the other side should show: camera on or off, muted, and a request to switch to video.
        case callState
        /// A group call: the invitation (it rings), someone joining, and a member who is already there answering a join.
        case callInvite, callJoin, callPresent
        /// Between this person's own devices: the list of devices changed (one was linked or removed).
        case devicesChanged
        /// Nothing to show: the sender has a new delivery key, which every message carries. Sent after a block or leaving a
        /// group, to contacts and to the person's own devices, so a friend's next call still rings.
        case keyUpdate
        /// Between this person's own devices: settings that belong to the person, not the device (blocks, mutes, pins, nicknames,
        /// name, photo, and a few privacy choices).
        case preferences

        /// Worth alerting a sleeping phone for. Typing notices, receipts and the like are not: they would
        /// wake the phone for nothing the person needs to see.
        var notifies: Bool {
            switch self {
            case .request, .accept, .text, .edit, .react, .groupInvite, .callOffer, .callInvite: return true
            default: return false
            }
        }
    }

    var kind: Kind
    /// The sender's display name, with a request or an acceptance.
    var name: String? = nil
    var text: String? = nil
    /// When it was sent, in seconds. Used to ignore a typing notice that arrives late.
    var at: Double? = nil
    /// A text message with the time it was sent put in it (inside the encrypted message, so the server learns nothing). The
    /// other phone shows this time, never later than when the message arrived. Anything else is left as it is.
    func withSendTime(_ now: Date = Date()) -> Payload {
        guard kind == .text, at == nil else { return self }
        var stamped = self
        stamped.at = now.timeIntervalSince1970
        return stamped
    }
    /// A text message's identifier, so the other phone can say it arrived or was read.
    var id: String? = nil
    /// The messages a delivered, read or delete notice is about.
    var ids: [String]? = nil
    /// For a reply: the message being answered, a short piece of its text, and whether the sender wrote it.
    var quoteID: String? = nil
    var quoteText: String? = nil
    var quoteMine: Bool? = nil
    /// Who is mentioned in a group message, and where in the text. Each range is of `text` (counted in characters).
    var mentions: [Mention]? = nil
    /// Seconds a message lasts after it is sent or opened. Nil or 0 means it stays.
    /// A `timer` notice carries the chat's new setting here.
    var expires: Double? = nil
    /// The sender's delivery key: what lets this person send to them without signing in, as in sealed sender.
    /// Carried in every message, so a contact always has the current one.
    var deliveryKey: Data? = nil
    /// For a message in a group: which group, and the version and fingerprint of the sender's copy.
    var group: GroupRef? = nil
    /// With an invitation or a change: the group's state.
    var state: GroupState? = nil
    /// Photos, files and voice notes sent with the message: where each is and how to open it.
    var attachments: [AttachmentPointer]? = nil
    /// The sender's profile photo, with an acceptance or a profile update: a small JPEG, sent only to people they know.
    var avatar: Data? = nil
    /// With a profile update: the photo was taken away.
    var removeAvatar: Bool? = nil
    /// A card for a web address in the text, made on the sender's phone.
    var linkPreview: LinkPreview? = nil
    /// With a request: the server's signed statement of how old the sender's account is.
    var ageProof: AgeProof? = nil
    /// The sender's proof that its key is in the public key list, so the person reading can check it.
    var transparency: TransparencyProof? = nil
    /// With a call kind: what the call needs.
    var call: CallSignal? = nil
    /// A copy of something this person's OTHER device did, sent so their devices stay in step. For a one-to-one chat it
    /// names who it was sent to; for a group, the group is in `group` and this is just true.
    var synced: Bool? = nil
    var syncedTo: String? = nil
    /// With a request this device sends: who it is to, so the person's other devices can show it as waiting for an answer.
    /// It stays on this phone and goes only to the person's own other devices, never to the person asked.
    var peer: SyncPeer? = nil
    /// With `preferences`: what changed, each with when, so the latest wins on every device.
    var preferences: [PreferenceChange]? = nil
    /// With `recoveryKey`: the 32 bytes the words stand for. Only ever sent to the person's own devices, sealed.
    var recoveryKey: Data? = nil
}

/// A member named in a message: their account, and the stretch of the text that names them ("@Maya").
struct Mention: Codable, Equatable, Hashable {
    var id: String
    var start: Int
    var length: Int
}

/// One setting that belongs to the person and follows them across their devices.
struct PreferenceChange: Codable, Equatable {
    var key: String
    var value: String
    /// When it was changed, in seconds.
    var at: Double
}

struct SyncPeer: Codable, Equatable {
    var name: String
    var handle: String
}

struct Incoming: Equatable, Codable {
    var from: String
    var payload: Payload
    /// The sender's device that sent it, when known.
    var device: UInt32? = nil
}

/// This phone's account, as other members of a group need it.
struct MessengerIdentity: Equatable {
    var accountID: String
    var deliveryKey: Data
}

/// Sends and receives encrypted messages.
@MainActor
protocol Messenger {
    /// This phone's account. Nil before an account exists.
    var me: MessengerIdentity? { get }
    /// What lets us send to this person without signing in, once we have heard from them.
    func deliveryKey(for accountID: String) -> Data?
    /// For one member of a group: spread over up to `spread` seconds so a message to many doesn't land at once,
    /// and with the delivery key the group gave us if none is known. Order to the same person is kept.
    func send(_ payload: Payload, to accountID: String, spread: TimeInterval, deliveryKey: Data?) async throws
    /// False when there is nothing to poll.
    var isLive: Bool { get }
    /// True while the live connection to the server is up.
    var socketConnected: Bool { get }
    /// Yields each time the server says something is waiting, and once on every (re)connect.
    func wakeups() -> AsyncStream<Void>
    func send(_ payload: Payload, to accountID: String) async throws
    /// Tells this person's other devices what this device just did, so they stay in step. Best effort: what the person did
    /// has already happened, and a device that is away catches up from the server when it returns.
    func syncToOtherDevices(_ payload: Payload) async
    /// Looks for devices that were linked or removed, and sets up encryption with the new ones.
    func refreshOwnDevices() async
    /// The devices on this account other than this one, as last known.
    func otherDevices() -> [DeviceInfo]
    /// Collects, decrypts and acknowledges what is waiting.
    func receive() async throws -> [Incoming]
    /// Messages already read for the app while it was closed (by the notification extension). Local only: no waiting
    /// on the network, so the app can show them the moment it opens.
    func takeWaiting() -> [Incoming]
    /// Forgets every session. The account is gone.
    func reset()
    /// Starts every conversation over with new keys, but keeps what is known about contacts. For taking the same account
    /// over again on a device that keeps its chats.
    func resetSessions()
    /// The number to compare with this person. Nil until their key has been seen.
    func safetyNumber(with accountID: String) -> SafetyNumber?
    /// Forgets the conversation with one of this person's devices (not their key), so the next message to them starts a
    /// new one with fresh keys. With no device, all of theirs.
    func resetSession(with accountID: String, device: UInt32?)
    /// The saved identity key of each contact, to keep in the recovery record.
    func identityKeys() -> [String: Data]
    /// Keys from the recovery record, on a restored device. A key already saved is left as it is.
    func adoptContactKeys(_ keys: [String: Data])
    /// Delivery keys from the recovery record, so a restored device can reach its contacts sealed.
    func adoptDeliveryKeys(_ keys: [String: Data])
    /// The person marked this contact Verified by hand, or took that back. False if there is no saved key to mark.
    func setKeyVerified(_ verified: Bool, for accountID: String) -> Bool
    /// A contact shown as Verified from before: marked only if this device already held their key then. False if not.
    func adoptEarlierVerification(of accountID: String) -> Bool
    /// The person deleted the chat with this account.
    func noteChatDeleted(_ accountID: String, verified: Bool)
    /// The person is adding this account again: a key never confirmed is forgotten if they had deleted the chat.
    func startFreshIfDeleted(_ accountID: String)
    /// Whether the chat with this contact should say that the automatic check did not finish.
    func keyCheckLine(for accountID: String) -> Bool
    /// "Not now": the line is not shown for this contact again.
    func dismissKeyCheckLine(for accountID: String)
    /// Asks again about first contacts whose check has not finished, a few at a time.
    func recheckContacts() async
    /// Makes a new delivery key: the old one stops working at once. False if it could not be done. Nothing changes then.
    func rotateDeliveryKey() async -> Bool
    /// Keeps a supply of one-time keys on the server. Cheap to call often.
    func maintainKeys() async
    /// Tells the server where Apple should alert this phone, or nil to stop alerts.
    func setPushToken(_ token: Data?, sandbox: Bool) async throws
    /// A fresh signed statement of this account's age, to put inside a request. Nil if the server can't make one.
    func ageProof() async -> AgeProof?
    /// Access to the call relay for one call, or nil when there is no relay (yet).
    func relayServers() async -> [RelayServer]?
    /// Tells the server where Apple should ring this phone for a call, or nil to stop calls ringing it.
    func setVoipToken(_ token: Data?, sandbox: Bool) async throws
    /// Checks this account's own entry in the public key list, and the list's latest head against what was seen before.
    func checkTransparency() async
    /// What the public key list says about a contact's key.
    func transparencyStatus(for accountID: String) -> TransparencyStatus
    /// Problems the key list showed, until the person has seen them.
    func transparencyAlerts() -> [TransparencyAlert]
    func dismissTransparencyAlert(_ id: String)
}

extension Messenger {
    func rotateDeliveryKey() async -> Bool { false }
    func resetSession(with accountID: String, device: UInt32?) {}
    func identityKeys() -> [String: Data] { [:] }
    func adoptContactKeys(_ keys: [String: Data]) {}
    func adoptDeliveryKeys(_ keys: [String: Data]) {}
    func setKeyVerified(_ verified: Bool, for accountID: String) -> Bool { true }
    func adoptEarlierVerification(of accountID: String) -> Bool { true }
    func noteChatDeleted(_ accountID: String, verified: Bool) {}
    func startFreshIfDeleted(_ accountID: String) {}
    func keyCheckLine(for accountID: String) -> Bool { false }
    func dismissKeyCheckLine(for accountID: String) {}
    func recheckContacts() async {}
    func ageProof() async -> AgeProof? { nil }
    func relayServers() async -> [RelayServer]? { nil }
    func setVoipToken(_ token: Data?, sandbox: Bool) async throws {}
    func checkTransparency() async {}
    func transparencyStatus(for accountID: String) -> TransparencyStatus { .unverified }
    func transparencyAlerts() -> [TransparencyAlert] { [] }
    func dismissTransparencyAlert(_ id: String) {}
}

extension Messenger {
    func resetSessions() {}
    func send(_ payload: Payload, to accountID: String, spread: TimeInterval, deliveryKey: Data?) async throws {
        try await send(payload, to: accountID)
    }
    func syncToOtherDevices(_ payload: Payload) async {}
    func refreshOwnDevices() async {}
    func otherDevices() -> [DeviceInfo] { [] }
}

@MainActor
struct NoMessenger: Messenger {
    nonisolated init() {}
    var me: MessengerIdentity? { nil }
    func deliveryKey(for accountID: String) -> Data? { nil }
    var isLive: Bool { false }
    var socketConnected: Bool { false }
    func wakeups() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func send(_ payload: Payload, to accountID: String) async throws { throw AccountError.noAccount }
    func receive() async throws -> [Incoming] { [] }
    func takeWaiting() -> [Incoming] { [] }
    func reset() {}
    func safetyNumber(with accountID: String) -> SafetyNumber? { nil }
    func maintainKeys() async {}
    func setPushToken(_ token: Data?, sandbox: Bool) async throws {}
}

/// When the one-time keys on the server need topping up.
enum KeyTopUp {
    /// Below this many of either kind, add more.
    static let lowWater = 10
    /// How many of each kind to add.
    static let batch = 20

    static func needsMore(oneTime: Int, postQuantum: Int) -> Bool {
        oneTime < lowWater || postQuantum < lowWater
    }
}

@MainActor
final class ServerMessenger: Messenger {
    private let accounts: ServerAccounts
    private let stateFile: URL
    private let lock: FileLock
    private let inbound: InboundStore

    var isLive: Bool { true }
    private(set) var socketConnected = false

    init(accounts: ServerAccounts,
         stateFile: URL = AppGroup.directory.appending(path: "Messages/protocol.json"),
         vault: LocalVault = .shared,
         trustRoot: PublicKey = SealedSenderTrust.root) {
        self.accounts = accounts
        self.stateFile = stateFile
        self.vault = vault
        self.trustRoot = trustRoot
        let folder = stateFile.deletingLastPathComponent()
        lock = FileLock(url: folder.appending(path: "state.lock"))
        inbound = InboundStore(file: folder.appending(path: "inbound.json"), vault: vault)
    }

    private let trustRoot: PublicKey
    /// The server's note of who this device is, sealed into every message. Good for a day. It is kept on the phone,
    /// encrypted, so the app and its extensions share one and don't ask again each time they start: the server limits
    /// how often it is asked, and a refusal would leave a message "Not sent".
    private var senderCertificate: SenderCertificate?
    private var certificateFetch: Task<SenderCertificate, Error>?
    /// Goes up when the certificate is thrown away, so a request still on its way doesn't bring the old one back.
    private var certificateGeneration = 0
    private static let certificatePurpose = "sender.certificate"
    private var certificateFile: URL { stateFile.deletingLastPathComponent().appending(path: "sender-certificate") }

    /// A certificate for this device. Every message is sealed, so without one nothing is sent: a message that
    /// named its sender in the clear would be worse than one that waits.
    private func certificate(_ account: DeviceAccount) async throws -> SenderCertificate {
        if let held = senderCertificate, usable(held, for: account) { return held }
        if let stored = try? Data(contentsOf: certificateFile),
           let plain = try? vault.open(stored, purpose: Self.certificatePurpose),
           let saved = try? SenderCertificate(plain), usable(saved, for: account) {
            senderCertificate = saved
            return saved
        }
        // Several messages at once ask the server once between them.
        if let certificateFetch {
            let fetched = try await certificateFetch.value
            if usable(fetched, for: account) { return fetched }
        }
        let fetch = Task { try await self.requestCertificate(account) }
        certificateFetch = fetch
        defer { if certificateFetch == fetch { certificateFetch = nil } }
        return try await fetch.value
    }

    /// Whether a certificate is this device's, with these keys, signed by our server and good for another hour.
    private func usable(_ certificate: SenderCertificate, for account: DeviceAccount) -> Bool {
        guard certificate.senderUuid.lowercased() == account.accountID?.lowercased(),
              certificate.deviceId == UInt32(account.device),
              let identity = try? IdentityKeyPair(bytes: account.identityKeyPair),
              certificate.publicKey.serialize() == identity.publicKey.serialize() else { return false }
        let inAnHour = UInt64((Date().timeIntervalSince1970 + 3_600) * 1_000)
        return (try? certificate.validate(trustRoot: trustRoot, time: inAnHour)) == true
    }

    private func requestCertificate(_ account: DeviceAccount) async throws -> SenderCertificate {
        let generation = certificateGeneration
        let (status, data) = try await accounts.request("GET", "v1/sender-certificate", body: nil, as: account)
        if status == 503 {
            AppLog.error("messages", "The server can't make sender certificates, so nothing is sent")
            throw AccountError.cannotSendSecurely
        }
        guard (200..<300).contains(status) else { throw accounts.error(for: status, data) }
        struct Issued: Decodable {
            var certificate: Data
        }
        let issued = try JSONDecoder().decode(Issued.self, from: data)
        let certificate = try SenderCertificate(issued.certificate)
        guard generation == certificateGeneration else { return certificate }
        senderCertificate = certificate
        // If it can't be saved it is still used, and asked for again next time.
        if let sealed = try? vault.seal(issued.certificate, purpose: Self.certificatePurpose) {
            try? FileManager.default.createDirectory(at: certificateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? sealed.write(to: certificateFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return certificate
    }

    private func forgetCertificate() {
        certificateGeneration += 1
        certificateFetch = nil
        senderCertificate = nil
        try? FileManager.default.removeItem(at: certificateFile)
    }

    private let vault: LocalVault

    // MARK: Live connection

    /// Keeps a connection to the server open, so a message arrives the moment it is stored.
    /// The server sends the word "inbox"; the caller then collects the messages. If the
    /// connection drops it is reopened, waiting a little longer each time it fails.
    func wakeups() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { await self.runSocket(continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runSocket(_ wake: AsyncStream<Void>.Continuation) async {
        var delay = 1.0
        while !Task.isCancelled {
            if let (account, _) = try? signedInAccount(), let request = accounts.socketRequest(for: account) {
                let socket = accounts.session.webSocketTask(with: request)
                socket.resume()
                // When the app leaves the screen this is cancelled, and the connection must close at once. Left
                // open, the server believes the phone is awake and sends no alert for the next message.
                await withTaskCancellationHandler {
                    do {
                        // The first frame proves the server accepted the connection.
                        _ = try await socket.receive()
                        socketConnected = true
                        delay = 1
                        AppLog.info("socket", "Connected")
                        wake.yield()
                        while !Task.isCancelled {
                            _ = try await socket.receive()
                            wake.yield()
                        }
                    } catch {
                        if !Task.isCancelled { AppLog.error("socket", "Disconnected, code \((error as NSError).code)") }
                    }
                } onCancel: {
                    socket.cancel(with: .goingAway, reason: nil)
                }
                socketConnected = false
                socket.cancel(with: .goingAway, reason: nil)
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 30)
        }
        socketConnected = false
    }

    // MARK: Sending

    /// Each send to a person waits for the one before it, so messages reach them in the order they were written.
    /// Without this, "accepted" could arrive after the first message that follows it. Sends to different
    /// people go side by side, so a message to a group of 100 doesn't wait in one long line.
    private var chains: [String: Task<Void, Never>] = [:]

    var me: MessengerIdentity? {
        guard let account = try? accounts.savedAccount(), let id = account.accountID else { return nil }
        return MessengerIdentity(accountID: id, deliveryKey: account.registration.deliveryKey)
    }

    func deliveryKey(for accountID: String) -> Data? {
        guard let (account, myID) = try? signedInAccount() else { return nil }
        return (try? locked(account, myID) { $0.deliveryKey(for: accountID) }) ?? nil
    }

    func send(_ payload: Payload, to accountID: String) async throws {
        try await send(payload, to: accountID, spread: 0, deliveryKey: nil)
    }

    func send(_ payload: Payload, to accountID: String, spread: TimeInterval, deliveryKey memberKey: Data?) async throws {
        let payload = payload.withSendTime()
        let previous = chains[accountID]
        let work = Task<Void, Error> {
            await previous?.value
            // A random wait, in this person's place in the line, so the copies for a group don't all arrive together.
            if spread > 0 { try? await Task.sleep(for: .seconds(Double.random(in: 0...spread))) }
            do {
                try await self.deliver(payload, to: accountID, memberKey: memberKey)
            } catch SignalError.untrustedIdentity {
                // Their key is not the one we know. Nothing is sent until the person has checked it.
                throw AccountError.safetyNumberChanged
            }
        }
        chains[accountID] = Task { _ = try? await work.value }
        try await work.value
    }

    private func deliver(_ payload: Payload, to accountID: String, memberKey: Data? = nil) async throws {
        let (account, myID) = try signedInAccount()
        guard accountID != myID else { throw AccountError.ownHandle }
        // The list does not agree with the key saved for them: nothing is sent, unless the person has checked that key
        // themselves. With no saved key yet, the check is simply made again when the keys are fetched.
        if TransparencyTrust.logKey != nil,
           try locked(account, myID, { $0.listBlocks(accountID) }) {
            throw AccountError.transparencyFailure
        }
        var payload = payload
        payload.deliveryKey = account.registration.deliveryKey
        let syncPeer = payload.peer
        payload.peer = nil
        // Show them the proof that our key is in the public key list: always with a request or an acceptance, and
        // with a message when the list has moved on since the last one we showed them. It is for our own account, so
        // asking for it tells the server nothing about who we write to.
        var proofEpoch: Int?
        if [.request, .accept, .text].contains(payload.kind), let proof = await ownTransparencyProof(account, myID) {
            let held = try? locked(account, myID) { ($0.snapshot.transparency?.sentEpoch[accountID], $0.snapshot.transparency?.sentAt?[accountID]) }
            // Shown again at least once a day: the list may not move for a long time, and a person who started over (a new
            // phone, a restore) has forgotten it, so waiting for the next epoch could leave them without it for good.
            let stale = held?.1.map { Date().timeIntervalSince($0) > 24 * 3_600 } ?? true
            if payload.kind != .text || (held?.0 ?? 0) < proof.head.epoch || stale {
                payload.transparency = proof
                proofEpoch = proof.head.epoch
            }
        }
        let plaintext = MessagePadding.padded(try JSONEncoder().encode(payload))
        let sender = try await certificate(account)

        // Start over with fresh keys if we know nothing of this person, or have no session we can use.
        var devices = try locked(account, myID) { crypto -> [DeviceInfo]? in
            guard let known = crypto.snapshot.knownDevices[accountID],
                  known.allSatisfy({ crypto.hasUsableSession(with: accountID, device: $0.deviceNumber) }) else { return nil }
            return known
        }
        if devices == nil { devices = try await startSessions(with: accountID) }

        for attempt in 0..<2 {
            let copies: [[String: Any]]
            do {
                copies = try locked(account, myID) { crypto in
                    try devices!.map { device -> [String: Any] in
                        // Sealed: the sender's name is inside, readable only by the person it is for.
                        let envelope = try crypto.sealedEncrypt(plaintext, to: accountID, device: device.deviceNumber,
                                                                certificate: sender)
                        return ["deviceNumber": device.deviceNumber, "registrationId": device.registrationId,
                                "envelope": envelope.base64EncodedString()]
                    }
                }
            } catch SignalError.sessionNotFound where attempt == 0 {
                AppLog.info("messages", "No usable session, starting a new one")
                devices = try await startSessions(with: accountID)
                continue
            }
            // Only a call's first offer to one person, or the invitation to a group call, rings. The others in a group call
            // have answered by the time they send to each other.
            let rings = (payload.kind == .callOffer && payload.call?.group == nil) || payload.kind == .callInvite
            let body = Self.sendBody(to: accountID, copies: copies, urgent: payload.kind.notifies, ring: rings,
                                     online: payload.kind == .typing || payload.kind == .typingStopped)
            // With their delivery key the server is not told who is sending. Without it (a first request,
            // or an old chat), the call is signed in, and the server stores nothing about it.
            // Their key from an earlier message, or else the one their group gave us: either way the server is not
            // told who is sending.
            let key = try locked(account, myID) { $0.deliveryKey(for: accountID) } ?? memberKey
            var (status, data) = try await accounts.request(
                "POST", "v1/messages", body: body, as: key == nil ? account : nil,
                headers: key.map { ["Delivery-Key": $0.base64EncodedString()] } ?? [:])
            if status == 401, key != nil {
                // The key is out of date, for instance after they restored their account. Sign in this once.
                try locked(account, myID) { $0.forgetDeliveryKey(for: accountID) }
                (status, data) = try await accounts.request("POST", "v1/messages", body: body, as: account)
            }

            if (200..<300).contains(status) {
                if let proofEpoch {
                    try? locked(account, myID) { crypto in
                        crypto.updateTransparency {
                            $0.sentEpoch[accountID] = proofEpoch
                            var times = $0.sentAt ?? [:]
                            times[accountID] = Date()
                            $0.sentAt = times
                        }
                    }
                }
                if Self.syncedKinds.contains(payload.kind), !(payload.synced ?? false) { await syncAfterSend(payload, to: accountID, peer: syncPeer) }
                return
            }
            if status == 409, attempt == 0 {
                // The person's devices changed. Learn the new list and try once more.
                struct Stale: Decodable { var devices: [DeviceInfo] }
                _ = try JSONDecoder().decode(Stale.self, from: data)
                devices = try await startSessions(with: accountID)
                continue
            }
            throw accounts.error(for: status, data)
        }
        throw AccountError.server(409)
    }

    /// Fetches someone's public keys, sets up encryption with each device and remembers the device list.
    private func startSessions(with accountID: String) async throws -> [DeviceInfo] {
        let (account, myID) = try signedInAccount()
        // This person's own account means their other devices: this one is never one to talk to.
        let own = accountID == myID
        let mine = UInt32(account.device)
        let body = try JSONSerialization.data(withJSONObject: ["accountId": accountID])
        let data = try await accounts.send("POST", "v1/keys/bundle", body: body, as: account)
        let bundle = try JSONDecoder().decode(KeyBundle.self, from: data)
        let devices = bundle.devices.filter { !own || $0.deviceNumber != mine }
            .map { DeviceInfo(deviceNumber: $0.deviceNumber, registrationId: $0.registrationId) }
        // The key first, then the public list's proof for it, then the sessions, under one lock: whatever fails, keys and
        // sessions stay as they were.
        try locked(account, myID) { crypto in
            try crypto.allOrNothing {
                try crypto.checkIdentity(bundle.identityKey, of: accountID)
                var listed = false
                // A missing proof never blocks. A proof that is there and wrong does. With no key, nothing is checked.
                if !own, TransparencyTrust.logKey != nil, let shown = bundle.transparency, let head = shown.head, let siblings = shown.siblings {
                    let outcome = crypto.recordTransparency(TransparencyProof(head: head, siblings: siblings),
                                                            accountID: accountID, identityKey: bundle.identityKey)
                    if outcome == .verified(epoch: head.epoch) {
                        listed = true
                    } else {
                        AppLog.error("transparency", "A contact's key does not match the public list")
                        // The key is the saved one (checked above). If the person compared it themselves, the list
                        // does not overrule them.
                        if !crypto.isVerifiedByHand(accountID) { throw AccountError.transparencyFailure }
                    }
                }
                let known = crypto.snapshot.knownDevices[accountID] ?? []
                try crypto.startSessions(with: accountID, from: bundle, keeping: known, skipping: own ? mine : nil)
                crypto.snapshot.knownDevices[accountID] = devices
                if !own && !listed { crypto.awaitKeyCheck(of: accountID) }
            }
        }
        return devices
    }

    // MARK: This person's other devices

    /// What this device did that the person's other devices should also show. Typing, receipts and calls are not here:
    /// each device handles those for itself.
    static let syncedKinds: Set<Payload.Kind> = [.text, .edit, .react, .delete, .timer, .request, .accept]
    private var syncedDigests: [String: Date] = [:]

    func otherDevices() -> [DeviceInfo] {
        guard let (account, myID) = try? signedInAccount() else { return [] }
        return ((try? locked(account, myID) { $0.snapshot.knownDevices[myID] }) ?? nil) ?? []
    }

    /// A message just went to someone: the person's other devices are told, so it shows there too. One copy per message,
    /// however many members of a group it went to.
    private func syncAfterSend(_ payload: Payload, to accountID: String, peer: SyncPeer?) async {
        guard !otherDevices().isEmpty else { return }
        var copy = payload
        copy.synced = true
        copy.transparency = nil
        copy.peer = peer
        if copy.group == nil { copy.syncedTo = accountID }
        else {
            var comparable = copy
            comparable.at = nil
            let digest = (try? JSONEncoder().encode(comparable)).map { Data(SHA256.hash(data: $0)).base64EncodedString() } ?? UUID().uuidString
            syncedDigests = syncedDigests.filter { Date().timeIntervalSince($0.value) < 120 }
            guard syncedDigests[digest] == nil else { return }
            syncedDigests[digest] = Date()
        }
        await syncToOtherDevices(copy)
    }

    /// How long a copy waits before it is sent, so it does not line up with the message it is a copy of: a few seconds for
    /// what the person just sent, up to a minute for settings, none for the things that must not wait (a new device, a call
    /// answered). Tests set these to nothing.
    var conversationDelay: ClosedRange<TimeInterval> = 0...6
    var preferenceDelay: ClosedRange<TimeInterval> = 10...60

    private enum Lane: Int { case immediate, conversation, preferences }
    private let laneLock = NSLock()
    private var laneItems: [Int: [Payload]] = [:]
    private var laneRunning: Set<Int> = []

    private static func lane(for kind: Payload.Kind) -> Lane {
        switch kind {
        case .devicesChanged, .recoveryKey, .callEnd: return .immediate
        case .preferences: return .preferences
        default: return .conversation
        }
    }

    /// Waits until the queued copies have gone. For the Share sheet, which ends as soon as it is done.
    func flushSync() async {
        while laneLock.withLock({ !laneRunning.isEmpty }) { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Queues a copy for the person's other devices. It returns at once; the copy goes after its delay, in order.
    func syncToOtherDevices(_ payload: Payload) async {
        guard !otherDevices().isEmpty else { return }
        let lane = Self.lane(for: payload.kind)
        laneLock.lock()
        laneItems[lane.rawValue, default: []].append(payload)
        let start = laneRunning.insert(lane.rawValue).inserted
        laneLock.unlock()
        if start { Task { await self.drain(lane) } }
    }

    private func drain(_ lane: Lane) async {
        let range = lane == .conversation ? conversationDelay : (lane == .preferences ? preferenceDelay : 0...0)
        let wait = range.upperBound > range.lowerBound ? Double.random(in: range) : range.lowerBound
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        while true {
            laneLock.lock()
            var batch = laneItems[lane.rawValue] ?? []
            laneItems[lane.rawValue] = []
            if batch.isEmpty { laneRunning.remove(lane.rawValue); laneLock.unlock(); return }
            laneLock.unlock()
            // Several changes to settings go as one message, the latest of each.
            if lane == .preferences { batch = [Self.merged(batch)] }
            for payload in batch {
                do { try await syncOut(payload) }
                catch { AppLog.error("sync", "Couldn't tell the other devices: \(type(of: error))") }
            }
        }
    }

    /// One message holding the latest of each setting that changed, and the newest photo.
    static func merged(_ batch: [Payload]) -> Payload {
        var latest: [String: PreferenceChange] = [:]
        var merged = batch.last ?? Payload(kind: .preferences)
        merged.avatar = nil
        for payload in batch {
            for change in payload.preferences ?? [] where (latest[change.key]?.at ?? -1) <= change.at { latest[change.key] = change }
            if let avatar = payload.avatar { merged.avatar = avatar }
        }
        merged.preferences = latest.values.sorted { $0.key < $1.key }
        return merged
    }

    private func syncOut(_ payload: Payload, retried: Bool = false) async throws {
        let (account, myID) = try signedInAccount()
        let mine = UInt32(account.device)
        var devices = otherDevices()
        guard !devices.isEmpty else { return }
        var payload = payload
        payload.deliveryKey = account.registration.deliveryKey
        let plaintext = MessagePadding.padded(try JSONEncoder().encode(payload))
        let sender = try await certificate(account)
        for attempt in 0..<2 {
            let usable = try locked(account, myID) { crypto in devices.allSatisfy { crypto.hasUsableSession(with: myID, device: $0.deviceNumber) } }
            if !usable { devices = try await startSessions(with: myID) }
            guard !devices.isEmpty else { return }
            let copies = try locked(account, myID) { crypto in
                try devices.map { device -> [String: Any] in
                    let envelope = try crypto.sealedEncrypt(plaintext, to: myID, device: device.deviceNumber, certificate: sender)
                    return ["deviceNumber": device.deviceNumber, "registrationId": device.registrationId,
                            "envelope": envelope.base64EncodedString()]
                }
            }
            var body: [String: Any] = ["accountId": myID, "messages": copies, "urgent": false, "except": mine]
            // A device tells its own others quietly: no alert, even if the person is away. (A new device is the exception.)
            body["urgent"] = payload.kind == .devicesChanged
            let data = try JSONSerialization.data(withJSONObject: body)
            // Sealed, with the account's delivery key and nobody signed in, like a message from a contact: the server is not
            // told who is sending. Signed in, it would see "this account wrote something" a moment after the sealed message
            // to a contact, and could match the two.
            let (status, answer) = try await accounts.request("POST", "v1/messages", body: data, as: nil,
                                                         headers: ["Delivery-Key": account.registration.deliveryKey.base64EncodedString()])
            if (200..<300).contains(status) { return }
            if status == 409, attempt == 0 { devices = try await startSessions(with: myID); continue }
            // The delivery key was changed a moment ago (after a block, say) and this send used the one before it: the new one
            // is saved a moment after the server has it, so it is read again and the send is tried once more.
            if status == 401, !retried {
                try await Task.sleep(for: .milliseconds(700))
                try await syncOut(payload, retried: true)
                return
            }
            throw accounts.error(for: status, answer)
        }
    }

    /// Looks for devices that were linked or removed since this one last looked, and starts encryption with new ones.
    func refreshOwnDevices() async {
        do {
            let (account, myID) = try signedInAccount()
            struct List: Decodable {
                struct Entry: Decodable { var deviceNumber: UInt32; var you: Bool }
                var devices: [Entry]
            }
            let list = try JSONDecoder().decode(List.self, from: try await accounts.send("GET", "v1/devices", body: nil, as: account))
            let others = Set(list.devices.filter { !$0.you }.map(\.deviceNumber))
            let known = Set(otherDevices().map(\.deviceNumber))
            guard others != known else { return }
            if others.isEmpty { try locked(account, myID) { $0.snapshot.knownDevices[myID] = [] }; return }
            _ = try await startSessions(with: myID)
        } catch {
            AppLog.error("sync", "Couldn't look for other devices: \(type(of: error))")
        }
    }

    // MARK: Linking a device

    /// What a new device needs to carry on this account's conversations: who the contacts are and which keys they have
    /// shown, so nothing looks changed. Never sessions (each device has its own with everyone) or any key of this device.
    func exportLinkState() throws -> Data {
        try lock.exclusively {
            var snapshot = try ProtocolStateFile(file: stateFile, vault: vault).read()
            snapshot.sessions = [:]
            snapshot.usedPreKeys = []
            snapshot.usedPostQuantumKeys = []
            snapshot.pendingIdentities = nil
            // A linked device has keys of its own, so what was read and refused here means nothing there.
            snapshot.reusableKeyUses = nil
            snapshot.readFirstMessages = nil
            snapshot.askedAgain = nil
            return try JSONEncoder().encode(Self.withDeviceNames(snapshot))
        }
    }

    /// A device on an older version looks for a contact's key under "accountID.deviceNumber", so what is sent to
    /// another device carries those names as well. This version moves them back to one per account when it loads.
    nonisolated static func withDeviceNames(_ snapshot: ProtocolSnapshot) -> ProtocolSnapshot {
        var copy = snapshot
        for (account, identity) in snapshot.identities where !account.contains(".") {
            for device in Set((snapshot.knownDevices[account] ?? []).map(\.deviceNumber) + [1]) {
                copy.identities["\(account).\(device)"] = identity
            }
        }
        return copy
    }

    /// Takes what a phone sent for a device being linked to its account.
    func adoptLinkState(_ data: Data) throws {
        let snapshot = try JSONDecoder().decode(ProtocolSnapshot.self, from: data)
        try lock.exclusively { ProtocolStateFile(file: stateFile, vault: vault).write(snapshot) }
        savedKeys = nil
    }

    // MARK: Receiving

    /// Collects what is waiting and returns everything not yet seen by the app, including what the
    /// notification extension read while the app was closed.
    func receive() async throws -> [Incoming] {
        // The app doesn't wait for the server's acknowledgement: what arrived is already saved, so a slow network must not
        // hold the messages back from the screen (or the "delivered" notice back from the sender).
        _ = try await collect(waitForAcknowledgement: false)
        return takeWaiting()
    }

    func takeWaiting() -> [Incoming] {
        takeKeyNotices() + ((try? lock.exclusively {
            var queue = inbound.load()
            guard !queue.items.isEmpty else { return [] }
            let items = queue.drain()
            inbound.save(queue)
            return items
        }) ?? [])
    }

    /// Contacts whose saved keys disagreed when they were moved over: each is warned about once.
    private func takeKeyNotices() -> [Incoming] {
        guard let (account, myID) = try? signedInAccount() else { return [] }
        return (try? locked(account, myID) { crypto -> [Incoming] in
            guard let accounts = crypto.snapshot.keyNotices, !accounts.isEmpty else { return [] }
            crypto.snapshot.keyNotices = nil
            return accounts.map { Incoming(from: $0, payload: Payload(kind: .identityChanged)) }
        }) ?? []
    }

    /// Fetches what is waiting, decrypts it, keeps it for the app, and tells the server. Returns what was new.
    /// The notification extension calls this to read a message and show it, and leaves the rest to the app.
    /// `waitForAcknowledgement: false` (the app) hands the messages back as soon as they are saved and tells the server in
    /// the background. The notification extension waits, because it may be stopped as soon as it finishes.
    func collect(waitForAcknowledgement: Bool = true) async throws -> [Incoming] {
        let (account, myID) = try signedInAccount()
        struct Waiting: Decodable {
            struct Item: Decodable {
                var id: String
                var envelope: Data
            }
            var messages: [Item]
        }
        let data = try await accounts.send("GET", "v1/messages", body: nil, as: account)
        let waiting = try JSONDecoder().decode(Waiting.self, from: data).messages
        guard !waiting.isEmpty else { return [] }

        let received = try locked(account, myID) { crypto -> [Incoming] in
            var queue = inbound.load()
            var made: [Incoming] = []
            for item in waiting where !queue.seen.contains(item.id) {
                do {
                    // Only sealed messages are read. Anything else, such as a plain note that claims a sender,
                    // fails to open here and is dropped: a sender named in the clear can't be trusted.
                    let envelope = try crypto.openSealed(item.envelope, trustRoot: trustRoot,
                                                         now: UInt64(Date().timeIntervalSince1970 * 1000))
                    let plaintext: Data
                    do {
                        try crypto.verify(envelope)
                        plaintext = try crypto.decrypt(type: envelope.type, body: envelope.body,
                                                       from: envelope.sender, device: envelope.device)
                    } catch MessageCrypto.Repeat.alreadyRead {
                        continue
                    } catch MessageCrypto.Repeat.refused {
                        // Perhaps a real message sent before we started over, so they are asked to send it again. The
                        // conversation is left alone, and a sender is asked at most once an hour.
                        AppLog.error("messages", "Refused a repeated first message")
                        if crypto.mayAskAgain(envelope.sender) {
                            made.append(Incoming(from: envelope.sender, payload: Payload(kind: .repeatRefused), device: envelope.device))
                        }
                        continue
                    } catch SignalError.untrustedIdentity {
                        // Not the key we know for them: refused.
                        AppLog.error("messages", "A contact's safety number changed")
                        made.append(Incoming(from: envelope.sender, payload: Payload(kind: .identityChanged)))
                        continue
                    } catch SignalError.duplicatedMessage {
                        // Already read once: nothing is lost.
                        continue
                    } catch let error as MessageCrypto.SealedSenderError {
                        // Not from who it says: dropped, as before.
                        throw error
                    } catch {
                        // It cannot be opened (for example the two phones no longer share a conversation). It is still dropped so it
                        // doesn't block the rest, but the app now says so and asks the sender to send it again.
                        AppLog.error("messages", "Couldn't open a message: \(type(of: error))")
                        made.append(Incoming(from: envelope.sender, payload: Payload(kind: .undecryptable), device: envelope.device))
                        continue
                    }
                    let payload = try JSONDecoder().decode(Payload.self, from: plaintext)
                    if let key = payload.deliveryKey, key.count == 16 { crypto.setDeliveryKey(key, for: envelope.sender) }
                    // Their proof that their key is in the public key list, checked against the key we hold for them.
                    if let proof = Clean.transparency(payload.transparency) { crypto.noteTransparency(proof, from: envelope.sender) }
                    // The main device's delivery key is the account's. A restore makes a new one, and the other devices
                    // take it from their own account only.
                    if envelope.sender == myID, envelope.device != account.device, let key = payload.deliveryKey,
                       key.count == 16, key != account.registration.deliveryKey {
                        var updated = (try? accounts.savedAccount()) ?? account
                        updated.registration.deliveryKey = key
                        try accounts.store.save(JSONEncoder().encode(updated))
                    }
                    made.append(Incoming(from: envelope.sender, payload: payload, device: envelope.device))
                } catch {
                    // A message that can't be read now never can. Drop it, so it doesn't block the rest.
                    AppLog.error("messages", "Couldn't read a message: \(type(of: error))")
                }
            }
            // Saved together with the session changes, before the server is told, so nothing is lost in between.
            queue.add(made, ids: waiting.map(\.id))
            inbound.save(queue)
            return made
        }
        AppLog.info("messages", "Received \(received.count) of \(waiting.count)")
        // Already decrypted and kept, so a failure to tell the server only means it offers them again,
        // and they are skipped as seen.
        let accounts = self.accounts
        let acknowledge: @Sendable () async -> Void = {
            let started = Date()
            do {
                let ids = try JSONSerialization.data(withJSONObject: ["ids": waiting.map(\.id)])
                _ = try await accounts.send("POST", "v1/messages/ack", body: ids, as: account)
                // Only the slow ones, with the time, so a stalled connection shows up in the log.
                let took = Date().timeIntervalSince(started)
                if took > 3 { AppLog.info("messages", "The server was slow to take the acknowledgement: \(Int(took)) s") }
            } catch {
                AppLog.error("messages", "Couldn't tell the server these arrived: \(error)")
            }
        }
        if waitForAcknowledgement { await acknowledge() } else { Task { await acknowledge() } }
        return received
    }

    func resetSessions() {
        try? lock.exclusively {
            let file = ProtocolStateFile(file: stateFile, vault: vault)
            var snapshot = try file.read()
            snapshot.sessions = [:]
            snapshot.knownDevices = [:]
            snapshot.usedPreKeys = []
            snapshot.usedPostQuantumKeys = []
            file.write(snapshot)
        }
        forgetCertificate()
    }

    func reset() {
        try? lock.exclusively {
            try? FileManager.default.removeItem(at: stateFile)
            inbound.clear()
        }
        savedKeys = nil
        forgetCertificate()
        vault.destroyKey()
    }

    /// The encryption sessions as plain JSON, to move to a new phone. The other phone seals them with its own key.
    func exportProtocolState() throws -> Data {
        try lock.exclusively { try JSONEncoder().encode(Self.withDeviceNames(try ProtocolStateFile(file: stateFile, vault: vault).read())) }
    }

    /// Takes the sessions from the phone this account is moving from.
    func importProtocolState(_ data: Data) throws {
        let snapshot = try JSONDecoder().decode(ProtocolSnapshot.self, from: data)
        try lock.exclusively { ProtocolStateFile(file: stateFile, vault: vault).write(snapshot) }
        savedKeys = nil
    }

    func safetyNumber(with accountID: String) -> SafetyNumber? {
        guard let (account, myID) = try? signedInAccount() else { return nil }
        return try? locked(account, myID) { $0.safetyNumber(with: accountID) } ?? nil
    }

    func resetSession(with accountID: String, device: UInt32?) {
        guard let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { $0.resetSession(with: accountID, device: device) }
    }

    func identityKeys() -> [String: Data] {
        if let savedKeys { return savedKeys }
        guard let (account, myID) = try? signedInAccount() else { return [:] }
        return (try? locked(account, myID) { $0.snapshot.identities }) ?? [:]
    }

    func adoptDeliveryKeys(_ keys: [String: Data]) {
        guard !keys.isEmpty, let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { crypto in
            for (contact, key) in keys where contact != myID && key.count == 16 && crypto.deliveryKey(for: contact) == nil {
                crypto.setDeliveryKey(key, for: contact)
            }
        }
    }

    func adoptContactKeys(_ keys: [String: Data]) {
        guard !keys.isEmpty, let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { crypto in
            var next = crypto.snapshot
            for (contact, key) in keys where contact != myID && next.identities[contact] == nil {
                guard (try? IdentityKey(bytes: key)) != nil else { continue }
                next.identities[contact] = key
            }
            crypto.snapshot = next
        }
    }

    func setKeyVerified(_ verified: Bool, for accountID: String) -> Bool {
        guard let (account, myID) = try? signedInAccount() else { return false }
        return (try? locked(account, myID) { $0.setVerifiedByHand(verified, for: accountID) }) ?? false
    }

    func adoptEarlierVerification(of accountID: String) -> Bool {
        guard let (account, myID) = try? signedInAccount() else { return false }
        return (try? locked(account, myID) { $0.adoptEarlierVerification(of: accountID) }) ?? false
    }

    func noteChatDeleted(_ accountID: String, verified: Bool) {
        guard let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { crypto in
            // A chat shown as Verified is never marked to be forgotten.
            if verified { crypto.adoptEarlierVerification(of: accountID) }
            else { crypto.noteChatDeleted(accountID) }
        }
    }

    func startFreshIfDeleted(_ accountID: String) {
        guard let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { $0.startFreshIfDeleted(accountID) }
    }

    func keyCheckLine(for accountID: String) -> Bool {
        guard let (account, myID) = try? signedInAccount() else { return false }
        return (try? locked(account, myID) { $0.keyCheckLine(for: accountID) }) ?? false
    }

    func dismissKeyCheckLine(for accountID: String) {
        guard let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { crypto in crypto.updateTransparency { $0.waiting?[accountID]?.dismissed = true } }
    }

    func recheckContacts() async { await recheckContacts(now: Date()) }

    /// Only contacts whose keys were already fetched from the server, signed in, so it learns little more by being asked.
    func recheckContacts(now: Date) async {
        guard TransparencyTrust.logKey != nil, let (account, myID) = try? signedInAccount(),
              let due = try? locked(account, myID, { $0.dueKeyChecks(now: now) }) else { return }
        struct Answer: Decodable { var head: TransparencyHead?; var siblings: [Data]? }
        for contact in due {
            guard let body = try? JSONSerialization.data(withJSONObject: ["accountId": contact]) else { continue }
            // No answer, an older server or an account still not listed all leave it waiting for the next time.
            guard let (status, data) = try? await accounts.request("POST", "v1/transparency/contact", body: body, as: account),
                  (200..<300).contains(status), let answer = try? JSONDecoder().decode(Answer.self, from: data),
                  let head = answer.head, let siblings = answer.siblings else { continue }
            try? locked(account, myID) { crypto in
                _ = crypto.noteTransparency(TransparencyProof(head: head, siblings: siblings), from: contact, now: now)
            }
        }
    }

    /// The sender marks the message "urgent" when it is one a person wants an alert for. The server can't tell,
    /// since everything it holds is sealed, and it uses this only to decide whether to wake a sleeping phone.
    static func sendBody(to accountID: String, copies: [[String: Any]], urgent: Bool, ring: Bool = false, online: Bool = false) -> Data {
        var body: [String: Any] = ["accountId": accountID, "messages": copies, "urgent": urgent]
        // Typing notices: kept only for a device that is connected now. Nobody reads one that waited.
        if online { body["online"] = true }
        // A call's offer also rings a locked phone. The server learns that something is a call, nothing else.
        if ring { body["ring"] = true }
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    // MARK: Key transparency

    private var lastOwnProofTry = Date.distantPast

    /// Proof that this account's key is in the public key list, checked against our own key. Cached for six hours; an
    /// account too new to be listed has none yet.
    private func ownTransparencyProof(_ account: DeviceAccount, _ myID: String, force: Bool = false) async -> TransparencyProof? {
        guard TransparencyTrust.logKey != nil else { return nil }
        let held = try? locked(account, myID) { $0.snapshot.transparency }
        if !force, let proof = held?.ownProof, let at = held?.ownCheckedAt, Date().timeIntervalSince(at) < 6 * 3_600 { return proof }
        // Not more than once a minute while waiting for a new account to be listed.
        guard Date().timeIntervalSince(lastOwnProofTry) > 60 || force else { return held?.ownProof }
        lastOwnProofTry = Date()
        guard let (status, data) = try? await accounts.request("GET", "v1/transparency/mine", body: nil, as: account),
              (200..<300).contains(status) else { return held?.ownProof }
        struct Mine: Decodable { var head: TransparencyHead?; var siblings: [Data]? }
        guard let mine = try? JSONDecoder().decode(Mine.self, from: data), let head = mine.head, let siblings = mine.siblings,
              let identity = try? IdentityKeyPair(bytes: account.identityKeyPair).identityKey.serialize() else { return nil }
        let proof = TransparencyProof(head: head, siblings: siblings)
        let outcome = TransparencyCheck.check(proof, accountID: myID, identityKey: Data(identity))
        try? locked(account, myID) { crypto in
            crypto.updateTransparency { state in
                switch outcome {
                case .verified:
                    state.ownProof = proof
                    state.ownCheckedAt = Date()
                    state.see(head)
                case .badSignature: state.alert(.badHead)
                case .mismatch: state.alert(.ownKeyMismatch)
                }
            }
        }
        if outcome != .verified(epoch: head.epoch) { AppLog.error("transparency", "Our own entry in the public list is wrong: \(outcome)") }
        return outcome == .verified(epoch: head.epoch) ? proof : nil
    }

    func checkTransparency() async {
        guard TransparencyTrust.logKey != nil, let (account, myID) = try? signedInAccount() else { return }
        _ = await ownTransparencyProof(account, myID, force: true)
        // The list's latest head, compared with what this phone has already seen.
        guard let (status, data) = try? await accounts.request("GET", "v1/transparency/head", body: nil, as: nil),
              (200..<300).contains(status), let head = try? JSONDecoder().decode(TransparencyHead.self, from: data) else { return }
        try? locked(account, myID) { crypto in
            crypto.updateTransparency { state in
                guard head.isSigned(by: TransparencyTrust.logKey) else { state.alert(.badHead); return }
                if let latest = state.latest, head.epoch < latest.epoch { state.alert(.rollback) } else { state.see(head) }
            }
        }
    }

    /// The relay access last fetched, and when to stop using it. Each set is good for about an hour, and the server only
    /// hands out so many (30 at once, then one every ten minutes), so a call uses the last set instead of asking again.
    private struct RelayCache { var servers: [RelayServer]; var fetched: Date; var ttl: TimeInterval }
    private let relayLock = NSLock()
    private var relayCache: RelayCache?

    func relayServers() async -> [RelayServer]? {
        let cached: RelayCache? = relayLock.withLock { relayCache }
        // Used for the first half of its life, so a call that lasts a while never runs out of it partway.
        if let cached, Date().timeIntervalSince(cached.fetched) < cached.ttl / 2 { return cached.servers }
        guard let (account, _) = try? signedInAccount(),
              let (status, data) = try? await accounts.request("GET", "v1/calls/relay", body: nil, as: account), (200..<300).contains(status) else {
            // The server said no or could not be reached: an older set is better than none while it is still valid.
            if let cached, Date().timeIntervalSince(cached.fetched) < cached.ttl * 0.9 { return cached.servers }
            return nil
        }
        // The server offers a few relays, each with its own password; the call picks whichever it can reach best.
        struct Offer: Decodable { var servers: [RelayServer]; var ttl: Double? }
        let offer = try? JSONDecoder().decode(Offer.self, from: data)
        let servers = offer?.servers
            ?? (try? JSONDecoder().decode(RelayServer.self, from: data)).map { [$0] } ?? []
        let usable = servers.filter { !$0.urls.isEmpty && !$0.username.isEmpty }
        guard !usable.isEmpty else { return nil }
        relayLock.withLock { relayCache = RelayCache(servers: usable, fetched: Date(), ttl: min(max(offer?.ttl ?? 3600, 300), 86_400)) }
        return usable
    }

    func setVoipToken(_ token: Data?, sandbox: Bool) async throws {
        let (account, _) = try signedInAccount()
        var body: [String: Any] = ["token": token?.base64EncodedString() ?? NSNull()]
        if token != nil { body["environment"] = sandbox ? "sandbox" : "production" }
        _ = try await accounts.send("PUT", "v1/voip-token", body: try JSONSerialization.data(withJSONObject: body), as: account)
    }

    func transparencyStatus(for accountID: String) -> TransparencyStatus {
        guard let (account, myID) = try? signedInAccount() else { return .unverified }
        return (try? locked(account, myID) { ($0.snapshot.transparency ?? TransparencyState()).status(for: accountID) }) ?? .unverified
    }

    func transparencyAlerts() -> [TransparencyAlert] {
        guard let (account, myID) = try? signedInAccount() else { return [] }
        return (try? locked(account, myID) { $0.snapshot.transparency?.alerts }) ?? []
    }

    func dismissTransparencyAlert(_ id: String) {
        guard let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { crypto in crypto.updateTransparency { $0.alerts.removeAll { $0.id == id } } }
    }

    /// The voucher is good for three days and made fresh every half day or so, so a request always carries one a
    /// recipient will believe. Asking is not tied to any request: the server is not told who it is for.
    private var heldAgeProof: (proof: AgeProof, fetched: Date)?

    func ageProof() async -> AgeProof? {
        if let held = heldAgeProof, Date().timeIntervalSince(held.fetched) < 12 * 3_600 { return held.proof }
        guard let account = try? signedInAccount().0,
              let (status, data) = try? await accounts.request("GET", "v1/age-voucher", body: nil, as: account), (200..<300).contains(status) else { return heldAgeProof?.proof }
        struct Issued: Decodable { var age: String; var issuedAt: Double; var signature: Data }
        guard let issued = try? JSONDecoder().decode(Issued.self, from: data) else { return nil }
        let proof = AgeProof(age: issued.age, issuedAt: issued.issuedAt, signature: issued.signature)
        heldAgeProof = (proof, Date())
        return proof
    }

    func setPushToken(_ token: Data?, sandbox: Bool) async throws {
        let (account, _) = try signedInAccount()
        var body: [String: Any] = ["token": token?.base64EncodedString() ?? NSNull()]
        if token != nil { body["environment"] = sandbox ? "sandbox" : "production" }
        _ = try await accounts.send("PUT", "v1/push-token", body: try JSONSerialization.data(withJSONObject: body), as: account)
        AppLog.info("notifications", token == nil ? "Push alerts turned off on the server" : "Push token sent to the server")
    }

    /// A different key from someone, noticed but not yet trusted. Used by tests.
    func safetyNumberChangedFlag(for accountID: String) -> Data? {
        guard let (account, myID) = try? signedInAccount() else { return nil }
        return (try? locked(account, myID) { $0.snapshot.pendingIdentities?[accountID] }) ?? nil
    }

    // MARK: Delivery keys (also used by tests)

    func knowsDeliveryKey(of accountID: String) -> Bool {
        guard let (account, myID) = try? signedInAccount() else { return false }
        return (try? locked(account, myID) { $0.deliveryKey(for: accountID) != nil }) ?? false
    }

    func setDeliveryKeyForTesting(_ key: Data, of accountID: String) {
        guard let (account, myID) = try? signedInAccount() else { return }
        try? locked(account, myID) { $0.setDeliveryKey(key, for: accountID) }
    }

    // MARK: One-time keys

    private var lastKeyCheck = Date.distantPast

    func rotateDeliveryKey() async -> Bool {
        guard let (account, _) = try? signedInAccount() else { return false }
        var key = Data(count: 16)
        guard key.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }) == errSecSuccess,
              let body = try? JSONSerialization.data(withJSONObject: ["deliveryKey": key.base64EncodedString()]),
              let (status, _) = try? await accounts.request("PUT", "v1/delivery-key", body: body, as: account),
              (200..<300).contains(status) else { return false }
        var updated = (try? accounts.savedAccount()) ?? account
        updated.registration.deliveryKey = key
        guard (try? accounts.store.save(JSONEncoder().encode(updated))) != nil else { return false }
        AppLog.info("messages", "New delivery key made")
        return true
    }

    /// Keeps the keys on the server fresh: replaces the signed and last-resort keys every couple of weeks,
    /// and when one-time keys are low, makes and uploads more. Each new conversation uses one one-time key,
    /// and without them the first message falls back to a weaker key.
    func maintainKeys() async {
        // At most every ten minutes, however often it is asked.
        guard Date().timeIntervalSince(lastKeyCheck) > 600 else { return }
        lastKeyCheck = Date()
        do {
            guard var account = try accounts.savedAccount(), let myID = account.accountID else { return }
            struct Counts: Decodable {
                var oneTimeKeys: Int
                var postQuantumKeys: Int
            }
            struct Body: Encodable {
                var signedKey: UploadKey?
                var lastResortKey: UploadKey?
                var oneTimeKeys: [UploadKey] = []
                var postQuantumKeys: [UploadKey] = []
            }
            let counts = try JSONDecoder().decode(
                Counts.self, from: try await accounts.send("GET", "v1/keys", body: nil, as: account))
            // Decided and saved while holding the lock, so a message being read at the same moment can't
            // use a key number we are about to give out again.
            let body = try locked(account, myID) { crypto -> Body in
                let snapshot = crypto.snapshot
                var body = Body()
                if account.rotationDue() {
                    let rotated = try account.rotateSignedKeys(usedPostQuantum: snapshot.usedPostQuantumKeys)
                    body.signedKey = rotated.signed
                    body.lastResortKey = rotated.lastResort
                }
                if KeyTopUp.needsMore(oneTime: counts.oneTimeKeys, postQuantum: counts.postQuantumKeys) {
                    let added = try account.addOneTimeKeys(
                        count: KeyTopUp.batch, used: (snapshot.usedPreKeys, snapshot.usedPostQuantumKeys))
                    body.oneTimeKeys = added.classic
                    body.postQuantumKeys = added.postQuantum
                }
                // Saved before they are uploaded, so a key the server hands out is never one we have lost.
                if body.signedKey != nil || !body.oneTimeKeys.isEmpty { try accounts.store.save(JSONEncoder().encode(account)) }
                return body
            }
            guard body.signedKey != nil || !body.oneTimeKeys.isEmpty else { return }
            _ = try await accounts.send("PUT", "v1/keys", body: JSONEncoder().encode(body), as: account)
            AppLog.info("keys", "Keys refreshed: \(body.signedKey != nil ? "signed keys replaced, " : "")\(body.oneTimeKeys.count) one-time keys added")
        } catch is CancellationError {
            lastKeyCheck = .distantPast
        } catch {
            AppLog.error("keys", "Couldn't check one-time keys: \(error)")
        }
    }

    // MARK: State

    /// The contacts' keys as last read, so building the recovery record does not open the file each time.
    private var savedKeys: [String: Data]?

    private func signedInAccount() throws -> (DeviceAccount, String) {
        guard let account = try accounts.savedAccount(), let id = account.accountID else {
            throw AccountError.noAccount
        }
        return (account, id)
    }

    /// Runs `body` with this phone's encryption state, read fresh from disk, while no other process (the app
    /// or the notification extension) touches it. Nothing slow belongs inside: no waiting on the network.
    /// If the state can't be read right now this throws, and the file is left exactly as it was.
    private func locked<T>(_ account: DeviceAccount, _ accountID: String,
                           _ body: (MessageCrypto) throws -> T) throws -> T {
        try lock.exclusively {
            let state = ProtocolStateFile(file: stateFile, vault: vault)
            let crypto = try MessageCrypto(account: account, accountID: accountID, snapshot: try state.read()) { snapshot in
                state.write(snapshot)
            }
            defer { savedKeys = crypto.snapshot.identities }
            return try body(crypto)
        }
    }
}
